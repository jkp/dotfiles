#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_tart-runners"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK" "${SOFTNET_WORK:-}"' EXIT
# A trusted executable's ancestors must be protected, including above the fixture.
SOFTNET_WORK="$(mktemp -d "$HOME/.tart-runners-test.XXXXXXXX")"
SOFTNET_WORK="$(cd "$SOFTNET_WORK" && pwd -P)"
export SOFTNET_WORK

export TEST_PAT="keychain-canary-$RANDOM" TEST_JIT="jit-canary-$RANDOM"
export TART_RUNNERS_REPOS='fixtures/quiet fixtures/wants-runner'
export TART_RUNNERS_IMAGE='fixture-base' TART_RUNNERS_ITERATIONS=1
export TART_RUNNERS_POLL_INTERVAL=15 TART_RUNNERS_BOOT_TIMEOUT=25
export TART_RUNNERS_IDLE_TIMEOUT=10 TART_RUNNERS_HARD_TIMEOUT=12 TART_RUNNERS_MAX_VMS=2
export TART_RUNNERS_CPUS=3 TART_RUNNERS_MEMORY_MB=6144
export TART_RUNNERS_LABELS='["jkp-personal","aRm64","fixture-only"]' TART_RUNNERS_GROUP_ID=29

mkdir "$WORK/bin"
jq_bin=$(type -aP jq | awk '$0 !~ /\/mise\/shims\// && !found {print; found=1}')
[[ -n "$jq_bin" ]] || { echo 'FAIL: jq is required'; exit 1; }
ln -s "$jq_bin" "$WORK/bin/jq"
timeout_bin=$(command -v gtimeout || command -v timeout)
# Ubuntu's multicall coreutils requires its original executable name.
ln -s "$timeout_bin" "$WORK/bin/${timeout_bin##*/}"
export PATH="$WORK/bin:/usr/bin:/bin"
# A PATH decoy must never be selected for a job boot.
printf '#!/bin/sh\nexit 99\n' > "$WORK/bin/softnet"
chmod 0755 "$WORK/bin/softnet"
TART_RUNNERS_VANILLA_IMAGE="fixture.invalid/sequoia@sha256:$(printf '%064d' 1)"
export TART_RUNNERS_VANILLA_IMAGE
cat > "$WORK/bin/tool" <<'STUB'
#!/bin/bash
set -euo pipefail
tool=${0##*/}
printf '%s %s\n' "$tool" "$*" >> "$STATE/calls"

shutdown_guest() {
  printf '%s\n' "$1" >> "$STATE/shutdowns"
  kill "$(cat "$1")"
}

case "$tool" in
  date) [[ "$*" == '+%s' ]]; cat "$STATE/time" ;;
  stat)
    target=${!#}
    [[ "$target" == / || "$TART_RUNNERS_SOFTNET" == "$target" || "$TART_RUNNERS_SOFTNET" == "$target/"* ]] || exit 99
    metadata=$(/usr/bin/stat "$@")
    owner=0
    if [[ ( "$MODE" == softnet-user && "$target" == "$TART_RUNNERS_SOFTNET" ) ||
      ( "$MODE" == softnet-dir-user && "$target" == "${TART_RUNNERS_SOFTNET%/*}" ) ||
      ( "$MODE" == softnet-parent-user && "$target" == "${TART_RUNNERS_SOFTNET%/libexec/softnet}" ) ]]; then owner=501; fi
    # Mock the UID only. stat, -u and -L see actual metadata on the fixtures.
    printf '%s%s\n' "$owner" "${metadata#"${metadata%% *}"}"
    ;;
  route)
    [[ "$HOME" == "$STATE/guest" && "$*" == '-n get default' ]] || exit 99
    printf '   route to: default\n  interface: en4\n' ;;
  networksetup)
    [[ "$HOME" == "$STATE/guest" ]] || exit 99
    case "$1" in
      -listnetworkserviceorder)
        printf '(1) Other Network\n(Hardware Port: Other Network, Device: en0)\n\n(2) Fixture Primary\n(Hardware Port: Ethernet, Device: en4)\n' ;;
      -setdnsservers)
        [[ "$2" == 'Fixture Primary' && $# == 4 && "$3" != "$4" && "$MODE" != dns-fail ]] || exit 1
        printf '%s\n' "$3" "$4" | awk -F '.' '
          NF != 4 || $1 < 1 || $1 >= 224 || $1 == 10 || $1 == 127 ||
          ($1 == 169 && $2 == 254) || ($1 == 172 && $2 >= 16 && $2 <= 31) ||
          ($1 == 192 && $2 == 168) || ($1 == 100 && $2 >= 64 && $2 <= 127) {exit 1}
          {for (i=1; i<=NF; i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1}
        '
        ;;
      *) exit 99 ;;
    esac ;;
  security)
    case "$MODE" in
      missing-key) exit 44 ;;
      locked-key) printf '%s\n' "$TEST_PAT"; exit 36 ;;
      stuck-key) exec /bin/sleep 20 ;;
    esac
    printf '%s\n' "$TEST_PAT"
    ;;
  sleep)
    if [[ "$MODE" == signal-capacity ]]; then touch "$STATE/capacity-wait"; exec /bin/sleep 8; fi
    if (( $1 >= 15 )); then
      echo "$(( $(cat "$STATE/time") + $1 ))" > "$STATE/time"
      exec /bin/sleep 0.02
    fi
    exec /bin/sleep "$@"
    ;;
  tart)
    case "$1" in
      list)
        case "$*" in
          *'--source oci'*) [[ "$MODE" == uncached ]] || printf '%s\n' "$TART_RUNNERS_VANILLA_IMAGE" ;;
          *'--format json'*)
            if [[ "$MODE" == signal-capacity || ( "$MODE" == capacity && ! -f "$STATE/capacity" ) ]]; then
              touch "$STATE/capacity"
              printf '[{"State":"running"},{"State":"running"}]\n'
            else
              printf '[{"State":"running"},{"State":"stopped"}]\n'
            fi ;;
          # Tart stops listing a VM directory once a killed delete has removed its disk image.
          *)
            echo >> "$STATE/local-lists"
            # The re-list after startup cleanup fails once.
            [[ "$MODE" != orphan-sweep-relist-fails || "$(wc -l < "$STATE/local-lists")" -ne 2 ]] || exit 1
            for dir in "$STATE/vms"/*; do [[ ! -d "$dir" || -e "$dir/orphan" ]] || printf '%s\n' "${dir##*/}"; done ;;
        esac ;;
      clone)
        if find "$TMPDIR" -type f -exec grep -lF -- "$TEST_JIT" {} + | grep . >/dev/null; then
          touch "$STATE/jit-on-disk"
        fi
        test -e "$STATE/vms/$2" || [[ "$2" == "$TART_RUNNERS_VANILLA_IMAGE" ]] || exit 1
        mkdir "$STATE/vms/$3"
        if [[ "$MODE" == signal-clone ]]; then touch "$STATE/clone-created"; exec /bin/sleep 8; fi
        ;;
      set) test -d "$STATE/vms/$2"; [[ "$*" == *'--cpu 3'* && "$*" == *'--memory 6144'* ]] ;;
      run)
        name=${!#}
        if [[ "$*" == *--net-softnet* ]]; then
          type -P softnet > "$STATE/boot-softnet-path"
        fi
        if [[ "$name" == *-build-* ]]; then
          trap 'exit 0' TERM
          printf '%s\n' "$name" >> "$STATE/boots"
          [[ "$MODE" != run-exits || "$(wc -l < "$STATE/boots")" -ne 2 ]] || exit 3
          printf '%s\n' "$$" > "$STATE/pid-$name"
          until (( SECONDS >= 45 )); do /bin/sleep 0.2; done
          exit 1
        fi
        printf '%s\n' "$$" > "$STATE/pid-$name"
        exec /bin/sleep 30
        ;;
      ip) printf '192.0.2.4\n' ;;
      stop)
        pidfile="$STATE/pid-${!#}"
        [[ ! -f "$pidfile" ]] || kill "$(cat "$pidfile")" 2>/dev/null || true
        ;;
      delete)
        if [[ "$MODE" == orphan-delete* ]]; then
          # Killed by its time limit after removing the disk image: the directory stays, unlisted.
          touch "$STATE/vms/${2:?}/orphan"
          exit 124
        fi
        rm -rf "$STATE/vms/${2:?}"
        # Something restores the orphaned VMs while startup cleanup runs, so Tart lists them again.
        [[ "$MODE" != orphan-sweep-restored ]] || rm -f "$STATE"/vms/*/orphan ;;
      rename)
        [[ "$MODE" != publish-fail || "$2" != *-build-* || "$2" == *-previous ]] || exit 1
        if [[ "$2" == *-build-* && "$2" != *-previous ]]; then
          [[ "$(wc -l < "$STATE/shutdowns")" -eq 2 && -f "$STATE/sshd-unloaded" ]] || exit 1
        fi
        test ! -e "$STATE/vms/$3"
        mv "$STATE/vms/$2" "$STATE/vms/$3"
        ;;
      exec)
        case "$2" in
          -i)
            if find "$TMPDIR" -type f -exec grep -lF -- "$TEST_JIT" {} + | grep . >/dev/null; then
              touch "$STATE/jit-on-disk"
            fi
            echo >> "$STATE/jit-attempts"
            if [[ "$MODE" == jit-write-fail || ( "$MODE" == jit-write-flaky && "$(wc -l < "$STATE/jit-attempts")" -eq 1 ) ]]; then
              # A misbehaving transport that echoes stdin must still not leak the JIT into the log.
              tee /dev/stderr
              echo 'Error: guest agent connection reset' >&2
              exit 1
            fi
            # A guest under host memory pressure can take longer than 15s to accept its first exec.
            [[ "$MODE" != jit-write-slow ]] || /bin/sleep 17
            # Between a configured 5s limit and the old 15s one, so a limit floored at 15s would let it succeed.
            [[ "$MODE" != jit-write-stuck ]] || /bin/sleep 9
            cat > "$STATE/exec.stdin" ;;
          *)
            if [[ "$2" == *-build-* ]]; then
              [[ "$(wc -l < "$STATE/boots")" -eq 2 ]] || exit 1
              case "$3" in
                netstat) exec "${@:3}" ;;
                true) [[ "$MODE" != guest-agent-missing && "$MODE" != run-exits ]] || exit 1; touch "$STATE/agent-ready" ;;
                sudo)
                  [[ "$4" == -n && -f "$STATE/agent-ready" ]] || exit 1
                  case "$5" in
                    launchctl) exec "${@:5}" ;;
                    /sbin/shutdown)
                      [[ "$*" == *' -h now' && -f "$STATE/sshd-unloaded" ]] || exit 1
                      shutdown_guest "$STATE/pid-$2"
                      ;;
                    *) exit 1 ;;
                  esac
                  ;;
                *) exit 1 ;;
              esac
              exit
            fi
            if [[ "${3:-}" == true ]]; then
              if [[ "$MODE" == signal-boot ]]; then touch "$STATE/agent-probe"; exec /bin/sleep 8; fi
              exit 0
            fi
            touch "$STATE/runner-started"
            case "$MODE" in
              failed) exit 7 ;;
              idle|hard|signal) exec /bin/sleep 8 ;;
              *) /bin/sleep 0.15 ;;
            esac ;;
        esac ;;
      *) exit 90 ;;
    esac ;;
  curl)
    method=GET path='' output='' headers='' payload=''
    while (( $# )); do
      case "$1" in
        -X|--request) method=$2; shift ;;
        -o|--output) output=$2; shift ;;
        -D|--dump-header) headers=$2; shift ;;
        -d|--data|--data-binary) payload=$2; shift ;;
        -H|--header|--write-out|--connect-timeout|--max-time) shift ;;
        https://*) path=$1 ;;
      esac
      shift
    done
    case "$path" in
      https://raw.githubusercontent.com/Homebrew/install/*)
        installer_ref=${path%/install.sh}
        [[ "${installer_ref##*/}" =~ ^[[:xdigit:]]{40}$ ]] || touch "$STATE/unpinned-installer"
        printf '%s\n' 'test "${NONINTERACTIVE:-}" = 1 && test "$MODE" != brew-fail'
        exit ;;
      https://github.com/actions/runner/releases/download/*)
        printf 'runner archive fixture\n' > "$output"
        exit ;;
      https://api.github.com/repos/*) ;;
      *) exit 91 ;;
    esac
    input=$(cat)
    [[ "$input" == *"Authorization: Bearer $TEST_PAT"* ]] || exit 92
    printf '%s %s\n' "$method" "$path" >> "$STATE/api"
    now=$(cat "$STATE/time")
    if [[ -f "$STATE/rate-until" && "$now" -lt "$(cat "$STATE/rate-until")" ]]; then
      touch "$STATE/rate-breach"
    fi
    code=200 body='{}' extra=''
    repo=${path#https://api.github.com/repos/}
    repo=${repo%%/actions/*}
    case "$method:$path" in
      GET:*/actions/runs\?*)
        body='{"workflow_runs":[]}'
        if [[ "$MODE" == rate-* && ! -f "$STATE/rate-until" ]]; then
          if [[ "$MODE" == rate-secondary || "$MODE" == rate-no-retry ]]; then
            code=403
            if [[ "$MODE" == rate-no-retry ]]; then code=429; fi
            echo "$((now + 60))" > "$STATE/rate-until"
          elif [[ "$MODE" == rate-retry ]]; then
            echo "$((now + 95))" > "$STATE/rate-until"
            code=429 extra=$'Retry-After: 95\r\n'
          else
            echo "$((now + 95))" > "$STATE/rate-until"
            code=403 extra=$(printf 'X-RateLimit-Remaining: 0\r\nX-RateLimit-Reset: %s\r' "$((now + 95))")$'\n'
          fi
        elif [[ "$path" == *status=queued* && ( "$repo" == */wants-runner || "$MODE" == rotate ) ]]; then
          id=123 head_repo=$repo
          case "$MODE" in
            fork) head_repo="someone/fork" ;;
            no-demand|sweep|rate-*) id=456 ;;
            delete-persistent) [[ ! -f "$STATE/delete-failed" ]] || id=456 ;;
            unsupported-label) id=457 ;;
          esac
          if [[ "$MODE" == capacity && "$input" == *'If-None-Match: "fixture"'* ]]; then
            code=304
            touch "$STATE/revalidated"
          else
            body=$(printf '{"workflow_runs":[{"id":%s,"head_repository":{"full_name":"%s"}}]}' "$id" "$head_repo")
          fi
        fi ;;
      GET:*/runs/123/jobs*) body='{"jobs":[{"status":"queued","labels":["aRm64","JkP-PeRsOnAl"]}]}' ;;
      GET:*/runs/456/jobs*) body='{"jobs":[{"status":"queued","labels":["other"]},{"status":"in_progress","labels":["jkp-personal"]}]}' ;;
      GET:*/runs/457/jobs*) body='{"jobs":[{"status":"queued","labels":["jkp-personal","gpu"]}]}' ;;
      GET:*/actions/runners\?*)
        body='{"total_count":0,"runners":[]}'
        if [[ "$MODE" == sweep ]]; then
          body='{"total_count":3,"runners":[
            {"id":41,"name":"tart-runners-recovered-1","status":"offline","busy":false},
            {"id":42,"name":"tart-runners-online-2","status":"online","busy":false},
            {"id":43,"name":"lark-e2e","status":"offline","busy":false}]}'
        fi ;;
      POST:*/actions/runners/generate-jitconfig)
        printf '%s\n' "$payload" > "$STATE/jit-request"
        if [[ -n "$output" && "$output" != - ]]; then touch "$STATE/jit-on-disk"; fi
        code=201
        id=789
        if [[ "$MODE" == delete-fail && -f "$STATE/delete-failed" ]]; then id=790; fi
        body="{\"runner\":{\"id\":$id},\"encoded_jit_config\":\"$TEST_JIT\"}" ;;
      GET:*/actions/runners/789|GET:*/actions/runners/790)
        if [[ "$MODE" == idle ]]; then body='{"busy":false}'; else body='{"busy":true}'; fi ;;
      DELETE:*/actions/runners/41) code=204 ;;
      DELETE:*/actions/runners/789)
        if [[ "$MODE" == delete-persistent || ( "$MODE" == delete-fail && ! -f "$STATE/delete-failed" ) ]]; then
          code=422; touch "$STATE/delete-failed"
        else
          code=404
        fi ;;
      DELETE:*/actions/runners/790) code=204 ;;
      *) exit 93 ;;
    esac
    printf 'HTTP/2 %s\r\netag: "fixture"\r\n%s\r\n' "$code" "$extra" > "$headers"
    if [[ "$code" != 304 ]]; then
      if [[ -n "$output" && "$output" != - ]]; then printf '%s\n' "$body" > "$output"; else printf '%s\n' "$body"; fi
    fi
    if [[ -n "$output" && "$output" != - ]]; then printf '%s' "$code"; else printf '\n%s' "$code"; fi
    ;;
  shasum)
    [[ "$1" == '-a' && "$2" == '256' && "$3" == '-c' ]] || exit 94
    read -r expected archive
    [[ "$expected" =~ ^[[:xdigit:]]{64}$ && -s "$archive" && "$MODE" != checksum-fail ]]
    ;;
  ssh)
    printf '%s\n' "$SSH_ASKPASS" > "$STATE/askpass-path"
    [[ "$SSH_ASKPASS_REQUIRE" == force && "$(find "$SSH_ASKPASS" -perm 700)" == "$SSH_ASKPASS" ]] || exit 1
    [[ "$("$SSH_ASKPASS")" == admin ]]
    last=${!#}
    export HOME="$STATE/guest"
    case "$last" in
      true) [[ "$MODE" != ssh-down ]] ;;
      'sudo -n /sbin/shutdown -h now')
        set -- "$STATE"/pid-*-build-*
        shutdown_guest "$1" ;;
      *launchctl*) exit 1 ;;
      *'tar -xzf'*) exec /bin/bash -c "$last" ;;
      *)
        # Anything else is the provisioning script. Run it as sshd would, with the script piped to stdin,
        # whatever the command text: the marker rewrite keeps Apple's fixed softwareupdate path in the fake guest.
        { if [[ "$MODE" == empty-script ]]; then cat > /dev/null; else cat; fi; } |
          sed "s|/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress|$STATE/clt-marker|g" |
          /bin/bash -c "$last" ;;
    esac
    ;;
  sudo)
    [[ "$1" != -n ]] || shift
    case "$1" in softwareupdate|install|launchctl|networksetup) exec "$@" ;; *) exit 95 ;; esac
    ;;
  softwareupdate)
    case "$1" in
      -l) test -e "$STATE/clt-marker"; printf '* Label: Command Line Tools for Xcode-15.3\n* Label: Command Line Tools for Xcode-16.4\n' ;;
      -i)
        if [[ "$MODE" == build-signal ]]; then
          touch "$STATE/clt-started"
          exec /bin/sleep 8
        fi
        [[ "$2" == 'Command Line Tools for Xcode-16.4' && "$MODE" != clt-fail ]]
        ;;
    esac ;;
  xcode-select) [[ "$1" == -p ]] ;;
  # Real guest commands (the Homebrew installer, brew) can read stdin to EOF.
  brew) cat > /dev/null; [[ "$1" == install && "$MODE" != agent-fail ]] ;;
  install)
    [[ "$MODE" != plist-fail ]] || exit 1
    dest=${!#}
    case "$dest" in
      /Library/LaunchDaemons/*|/Library/LaunchAgents/*) mkdir -p "$HOME${dest%/*}"; cp "${@: -2:1}" "$HOME$dest" ;;
      *) exit 96 ;;
    esac ;;
  tar)
    cat > "$STATE/archive.stdin"
    [[ "$MODE" != extract-fail && -d "$HOME/actions-runner" ]] || exit 1
    touch "$HOME/actions-runner/run.sh"
    chmod 700 "$HOME/actions-runner/run.sh"
    ;;
  launchctl)
    case "$1" in
      disable)
        if [[ "$MODE" == sshd-fail ]]; then echo 'launchctl: disable refused' >&2; exit 1; fi
        # The first attempt stalls until the caller's time limit kills it.
        if [[ "$MODE" == disable-flaky && ! -f "$STATE/disable-tried" ]]; then
          touch "$STATE/disable-tried"; echo 'stalled disabling sshd' >&2; exit 124
        fi
        if [[ "$MODE" == exec-stuck ]]; then exec /bin/sleep 8; fi
        if [[ "$MODE" == exec-slow ]]; then /bin/sleep 2; fi
        touch "$STATE/sshd-disabled" ;;
      bootout)
        # An unrelated failure that happens to look like "already unloaded".
        if [[ "$MODE" == bootout-unrelated ]]; then echo 'Boot-out failed: 3: No such process' >&2; exit 3; fi
        [[ -f "$STATE/sshd-disabled" && "$MODE" != bootout-fail ]] || exit 1
        # The first attempt unloads the service but its reply is lost.
        if [[ "$MODE" == bootout-lost-reply ]]; then
          if [[ -f "$STATE/sshd-unloaded" ]]; then echo 'Boot-out failed: 3: No such process' >&2; exit 3; fi
          touch "$STATE/sshd-unloaded"; exit 1
        fi
        touch "$STATE/sshd-unloaded" ;;
      print-disabled)
        [[ "$2" == system ]] || exit 1
        state=enabled token_on=disabled
        [[ "$MODE" != print-legacy ]] || { token_on=true state=false; }
        [[ ! -f "$STATE/sshd-disabled" || "$MODE" == print-enabled ]] || state=$token_on
        printf 'disabled services = {\n\t"com.apple.example" => enabled\n'
        if [[ "$MODE" == print-lookalike ]]; then
          printf '\t"com.openssh.sshd.extra" => disabled\n\t"not.com.openssh.sshd" => disabled\n'
        else
          printf '\t"com.openssh.sshd" => %s\n' "$state"
        fi
        printf '}\n' ;;
      *) exit 97 ;;
    esac ;;
  netstat)
    [[ "$*" == '-anp tcp' ]] || exit 99
    [[ "$MODE" != netstat-fail ]] || exit 1
    # A failed socket-table read can print only a diagnostic and still exit 0.
    if [[ "$MODE" == netstat-diag ]]; then echo 'netstat: sysctl: net.inet.tcp.pcblist_n: Cannot allocate memory' >&2; exit 0; fi
    # netstat prints its header only above a socket row, so a guest with no TCP sockets prints nothing.
    [[ "$MODE" != netstat-empty || ! -f "$STATE/sshd-unloaded" ]] || exit 0
    printf 'Active Internet connections (including servers)\n'
    printf 'Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)\n'
    # Look-alikes that are not an sshd listener: other ports, and an established connection from port 22.
    printf 'tcp4       0      0  192.0.2.4.22           192.0.2.1.50022        ESTABLISHED\n'
    printf 'tcp46      0      0  *.2222                 *.*                    LISTEN\n'
    printf 'tcp4       0      0  *.122                  *.*                    LISTEN\n'
    # launchd keeps listening until sshd is unloaded.
    if [[ "$MODE" == port-open || "$MODE" == port-open-v6 || ! -f "$STATE/sshd-unloaded" ]]; then
      if [[ "$MODE" == port-open-v6 ]]; then
        printf 'tcp6       0      0  ::1.22                 *.*                    LISTEN\n'
      else
        printf 'tcp46      0      0  *.22                   *.*                    LISTEN\n'
      fi
    fi ;;
  *) exit 98 ;;
esac
STUB
chmod +x "$WORK/bin/tool"
for cmd in date stat route networksetup security sleep tart curl shasum ssh sudo softwareupdate xcode-select brew install tar launchctl netstat; do
  ln -s tool "$WORK/bin/$cmd"
done

export MODE STATE HOME TMPDIR TART_HOME TART_RUNNERS_SOFTNET
fail() { printf 'FAIL (%s): %s\n' "$MODE" "$*" >&2; cat "$STATE/out" "$STATE/calls" >&2; exit 1; }
scenario() {
  MODE=$1 STATE="$WORK/$1"
  HOME="$STATE/home"
  TMPDIR="$STATE/tmp"
  TART_HOME="$STATE"
  mkdir -p "$STATE/vms" "$STATE/guest" "$HOME" "$TMPDIR"
  printf '1000000\n' > "$STATE/time"
  local parent="$SOFTNET_WORK/$MODE/parent"
  TART_RUNNERS_SOFTNET="$parent/libexec/softnet"
  mkdir -p "$parent/libexec"
  case "$MODE" in
    softnet-missing) ;;
    softnet-symlink)
      printf '#!/bin/sh\nexit 99\n' > "$STATE/target"
      chmod 4755 "$STATE/target"
      ln -s "$STATE/target" "$TART_RUNNERS_SOFTNET" ;;
    *)
      printf '#!/bin/sh\nexit 99\n' > "$TART_RUNNERS_SOFTNET"
      chmod 4755 "$TART_RUNNERS_SOFTNET"
      case "$MODE" in
        softnet-nosuid) chmod 0755 "$TART_RUNNERS_SOFTNET" ;;
        softnet-dir-group-write) chmod 0775 "$parent/libexec" ;;
        softnet-dir-other-write) chmod 0757 "$parent/libexec" ;;
        softnet-parent-write) chmod 0775 "$parent" ;;
        softnet-parent-link)
          mv "$parent" "$parent-real"
          ln -s "$parent-real" "$parent" ;;
      esac ;;
  esac
  : > "$STATE/calls"
  : > "$STATE/api"
}
run() { bash "$BIN" "$@" > "$STATE/out" 2>&1; }
called() { grep -Eq "$1" "$STATE/calls"; }
no_clone() { ! called '^tart clone ' || fail "cloned without capacity or demand"; }
check_cleanup() {
  local vm
  vm=$(awk '/^tart clone / {print $NF; exit}' "$STATE/calls")
  [[ -n "$vm" ]] || fail "no job VM was cloned"
  grep -Eq "^tart stop .*($vm)$" "$STATE/calls" || fail "VM was not stopped"
  grep -Fxq "tart delete $vm" "$STATE/calls" || fail "VM was not deleted"
  for vm in "$STATE/vms"/*; do
    [[ "${vm##*/}" == "$TART_RUNNERS_IMAGE" ]] || fail "test VM survived"
  done
  grep -q 'DELETE .*/fixtures/wants-runner/actions/runners/789$' "$STATE/api" || fail "registration survived"
}
terminate_at() {
  local marker=$1 pid status=0
  shift
  bash "$BIN" "$@" > "$STATE/out" 2>&1 &
  pid=$!
  local deadline=$((SECONDS + 20))
  until [[ -e "$STATE/$marker" || "$SECONDS" -ge "$deadline" ]] || ! kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.02; done
  if [[ ! -e "$STATE/$marker" ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "process did not reach $marker before the deadline"
  fi
  kill -TERM "$pid" 2>/dev/null || fail "process exited after reaching $marker"
  wait "$pid" || status=$?
  [[ "$status" == 143 ]] || fail "TERM at $marker returned $status"
}
base() { mkdir "$STATE/vms/$TART_RUNNERS_IMAGE"; }

scenario missing-key
run supervise || fail "a missing keychain item stopped supervise"
! called '^(tart|curl) ' || fail "accessed Tart or GitHub without a PAT"
grep -q 'no keychain item .*; idling' "$STATE/out" || fail "missing keychain item was not reported"

scenario missing-image
run supervise || fail "missing image caused a crash"
! grep -Eq '^GET .*/actions/runs\?|^POST ' "$STATE/api" || fail "polled demand without an image"
no_clone
grep -q 'run tart-runners build-image' "$STATE/out" || fail "missing image was not reported"

for denied in softnet-missing softnet-nosuid softnet-symlink softnet-user softnet-dir-user \
  softnet-dir-group-write softnet-dir-other-write softnet-parent-write softnet-parent-link \
  softnet-parent-user locked-key stuck-key; do
  scenario "$denied"
  base
  run supervise || fail "preflight failure crashed the daemon"
  ! called '^(tart|curl) ' || fail "failed preflight contacted Tart or GitHub"
  ! grep -Fq "$TEST_PAT" "$STATE/out" || fail "keychain stdout was disclosed"
  case "$denied" in
    softnet-*) grep -qi 'softnet.*idling' "$STATE/out" || fail "missing Softnet setup guidance" ;;
    *) grep -qi 'keychain.*failed.*idling' "$STATE/out" || fail "did not report the keychain failure" ;;
  esac
done

for rejected in fork unsupported-label; do
  scenario "$rejected"
  base
  run supervise || fail "demand poll failed"
  no_clone
  ! grep -q '^POST ' "$STATE/api" || fail "registered a runner for an ineligible job"
done

scenario sweep
base
mkdir "$STATE/vms/tart-runners-recovered-1" "$STATE/vms/lark-e2e"
run supervise || fail "startup sweep failed"
[[ ! -e "$STATE/vms/tart-runners-recovered-1" && -d "$STATE/vms/lark-e2e" ]] || fail "startup VM selection was incorrect"
read -r -a sweep_repos <<<"$TART_RUNNERS_REPOS"
for repo in "${sweep_repos[@]}"; do
  grep -Fq "DELETE https://api.github.com/repos/$repo/actions/runners/41" "$STATE/api" ||
    fail "offline registration survived in $repo"
done
! grep -Eq '^DELETE .*/(42|43)$' "$STATE/api" || fail "startup sweep deleted a live or unrelated registration"
no_clone

for mode in rate-retry rate-reset rate-secondary rate-no-retry; do
  scenario "$mode"
  base
  TART_RUNNERS_ITERATIONS=2 run supervise || fail "rate limit stalled the supervisor"
  [[ ! -f "$STATE/rate-breach" ]] || fail "made requests during rate-limit backoff"
  [[ "$(cat "$STATE/time")" -ge "$(cat "$STATE/rate-until")" ]] || fail "did not wait until the rate limit cleared"
  [[ "$(grep -c '/actions/runs?status=queued' "$STATE/api")" -gt 1 ]] || fail "did not resume demand checks"
  no_clone
done

scenario rotate
base
TART_RUNNERS_ITERATIONS=3 run supervise || fail "round-robin failed"
read -r -a expected_repos <<<"$TART_RUNNERS_REPOS"
expected=$(printf '%s\n' "${expected_repos[@]}" | sed 's|^|https://api.github.com/repos/|; s|$|/actions/runners/generate-jitconfig|')
first=$(head -1 <<<"$expected")
[[ "$(awk '/^POST / {print $2}' "$STATE/api")" == "$expected"$'\n'"$first" ]] || fail "did not rotate between busy repositories"

scenario delete-fail
base
TART_RUNNERS_ITERATIONS=2 run supervise || fail "failed deletion stopped the supervisor"
[[ "$(grep -c '^POST ' "$STATE/api")" -eq 2 ]] || fail "failed deletion blocked another job"
[[ "$(grep -c '^security ' "$STATE/calls")" -eq 2 ]] || fail "did not re-read the PAT on the next poll"
deletes=$(awk '/^DELETE / {sub(".*/", "", $2); print $2}' "$STATE/api")
[[ "$deletes" == $'789\n789\n790' ]] || fail "did not retry the failed registration before moving on"
grep -qi 'could not delete.*runner' "$STATE/out" || fail "deletion failure was silent"
check_cleanup

scenario delete-persistent
base
TART_RUNNERS_ITERATIONS=6 run supervise || fail "permanent deletion failure stopped the supervisor"
[[ "$(grep -c '^DELETE .*/789$' "$STATE/api")" -gt 1 && "$(grep -c '^DELETE .*/789$' "$STATE/api")" -lt 6 ]] ||
  fail "permanent failure was not retried with a bound"
[[ "$(grep -c '^security ' "$STATE/calls")" -eq 6 ]] || fail "retry interrupted the poll loop"
check_cleanup

scenario signal-capacity
base
TART_RUNNERS_ITERATIONS=2 terminate_at capacity-wait supervise
no_clone
! grep -q '^POST ' "$STATE/api" || fail "registered a runner while waiting for capacity"

scenario signal-clone
base
terminate_at clone-created supervise
check_cleanup

scenario signal-boot
base
terminate_at agent-probe supervise
check_cleanup

scenario no-demand
base
run supervise || fail "no-demand poll failed"
no_clone
! grep -q '^POST ' "$STATE/api" || fail "registered a runner for unrelated labels"

scenario capacity
base
TART_RUNNERS_ITERATIONS=2 TART_RUNNERS_POLL_INTERVAL=1 run supervise || fail "capacity retry failed"
called '^sleep 15$' || fail "poll interval was not clamped"
[[ -f "$STATE/revalidated" ]] || fail "second poll did not revalidate the run list"
[[ "$(grep -c '^tart clone ' "$STATE/calls")" == 1 ]] || fail "did not wait for a free slot"
grep -qi 'waiting' "$STATE/out" || fail "capacity wait was not reported"
check_cleanup

for result in success failed idle hard signal; do
  scenario "$result"
  base
  case "$result" in
    idle) TART_RUNNERS_IDLE_TIMEOUT=2 run supervise || fail "idle timeout stopped the supervisor" ;;
    hard) TART_RUNNERS_HARD_TIMEOUT=1 run supervise || fail "hard timeout stopped the supervisor" ;;
    signal) terminate_at runner-started supervise ;;
    *) run supervise || fail "supervisor failed" ;;
  esac
  check_cleanup
  called '^tart run --no-graphics --net-softnet-block=@host,224[.]0[.]0[.]0/4 [^ ]+$' ||
    fail "job VM did not block the runtime gateway and multicast"
  ! called '^tart run .*--net-softnet-(allow|expose)' || fail "job VM bypassed Softnet isolation"
  [[ "$(cat "$STATE/boot-softnet-path")" == "$TART_RUNNERS_SOFTNET" ]] ||
    fail "Tart did not resolve the verified Softnet executable first"
  [[ ! -f "$STATE/jit-on-disk" ]] || fail "JIT config was written to a host file"
  jq -e --argjson group "$TART_RUNNERS_GROUP_ID" --argjson labels "$TART_RUNNERS_LABELS" \
    '.runner_group_id == $group and .labels == $labels' "$STATE/jit-request" >/dev/null ||
    fail "JIT registration did not carry the configured runner group and labels"
  [[ "$(cat "$STATE/exec.stdin")" == "$TEST_JIT" ]] || fail "JIT config was not sent via guest stdin"
  ! grep -qF "$TEST_PAT" "$STATE/calls" "$STATE/out" "$STATE/exec.stdin" || fail "PAT escaped the API header"
  ! grep -qF "$TEST_JIT" "$STATE/calls" "$STATE/out" || fail "JIT config escaped guest stdin"
done
grep -q 'runner exited with status 0' "$WORK/success/out" || fail "successful runner completion was not observed"
grep -q 'runner exited with status 7' "$WORK/failed/out" || fail "failed runner completion was not observed"
[[ "$(grep -c 'GET .*/actions/runners/789$' "$WORK/idle/api")" -ge 2 ]] ||
  fail "runner status was not rechecked before idle teardown"
grep -qi 'idle timeout' "$WORK/idle/out" || fail "idle timeout was not reported"
grep -qi 'hard.*timeout' "$WORK/hard/out" || fail "hard timeout was not reported"

for jit_write in jit-write-flaky jit-write-fail; do
  scenario "$jit_write"
  base
  run supervise || fail "a failed JIT handoff stopped the supervisor"
  check_cleanup
  [[ "$(wc -l < "$STATE/jit-attempts")" -eq 2 ]] || fail "JIT handoff was not retried exactly once"
  grep -q 'JIT handoff attempt 1 failed with status 1 (guest agent unavailable)' "$STATE/out" ||
    fail "JIT handoff failure was not logged with its status and cause"
  ! grep -qF "$TEST_JIT" "$STATE/calls" "$STATE/out" || fail "JIT config escaped guest stdin"
done
[[ "$(cat "$WORK/jit-write-flaky/exec.stdin")" == "$TEST_JIT" ]] || fail "retried JIT handoff did not deliver the config"

scenario jit-write-slow
base
run supervise || fail "a slow JIT handoff stopped the supervisor"
[[ "$(wc -l < "$STATE/jit-attempts")" -eq 1 ]] || fail "a slow JIT handoff within the exec limit was cut short"
[[ "$(cat "$STATE/exec.stdin")" == "$TEST_JIT" ]] || fail "a slow JIT handoff did not deliver the config"
grep -q 'runner exited with status 0' "$STATE/out" || fail "runner did not start after a slow JIT handoff"
check_cleanup

scenario jit-write-stuck
base
TART_RUNNERS_EXEC_TIMEOUT=5 run supervise || fail "a stuck JIT handoff stopped the supervisor"
[[ "$(grep -c 'JIT handoff attempt [12] failed with status 124 (timed out)' "$STATE/out")" -eq 2 ]] ||
  fail "the configured exec limit did not bound each JIT handoff attempt"
! grep -q 'runner exited' "$STATE/out" || fail "runner started without its JIT config"
check_cleanup

scenario bad-exec-timeout-supervise
base
TART_RUNNERS_EXEC_TIMEOUT=bogus run supervise || fail "a bad exec timeout stopped supervise instead of idling"
grep -q 'TART_RUNNERS_EXEC_TIMEOUT.*idling' "$STATE/out" || fail "the bad exec timeout was not reported"
no_clone
grep -q 'runner exited with status 0' "$WORK/jit-write-flaky/out" || fail "runner did not start after a retried JIT handoff"
! grep -q 'runner exited' "$WORK/jit-write-fail/out" || fail "runner started without its JIT config"

# A delete killed after removing the disk image leaves a directory Tart no longer lists. The supervisor names it
# for a person to remove and changes nothing.
orphan_log() { grep -Fq "orphaned VM directory $1; remove it by hand" "$STATE/out"; }

scenario orphan-delete
base
run supervise || fail "a half-finished VM delete stopped the supervisor"
vm=$(awk '/^tart clone / {print $NF; exit}' "$STATE/calls")
grep -Fxq "tart delete $vm" "$STATE/calls" || fail "VM was not deleted"
grep -q 'DELETE .*/fixtures/wants-runner/actions/runners/789$' "$STATE/api" || fail "registration survived"
[[ -d "$STATE/vms/$vm" ]] || fail "removed a VM directory by hand"
orphan_log "$STATE/vms/$vm" || fail "the orphaned VM directory was not reported"

scenario orphan-sweep-relist-fails
base
run supervise || fail "a failed orphan re-list stopped the supervisor"
called '^tart clone ' || fail "a failed orphan re-list kept startup from polling for jobs"

scenario orphan-sweep-restored
base
mkdir -p "$STATE/vms/tart-runners-recovered-1" "$STATE/vms/tart-runners-coord-1797355585-32813-350"
touch "$STATE/vms/tart-runners-coord-1797355585-32813-350/orphan"
run supervise || fail "startup cleanup failed"
! grep -q 'orphaned VM directory' "$STATE/out" || fail "reported a VM that Tart lists again"

scenario orphan-sweep
base
job=tart-runners-coord-1797355585-32813-350
outside="$STATE/outside-tart"
mkdir -p "$outside" "$STATE/vms/$job" "$STATE/vms/tart-runners-not-a-job" "$STATE/vms/lark-e2e"
# Unlisted by Tart, like any directory without a disk image.
touch "$STATE/vms/$job/orphan" "$STATE/vms/tart-runners-not-a-job/orphan" "$STATE/vms/lark-e2e/orphan" "$outside/orphan"
ln -s "$outside" "$STATE/vms/tart-runners-coord-1797357299-32813-17059"
run supervise || fail "the orphan sweep stopped the supervisor"
orphan_log "$STATE/vms/$job" || fail "startup sweep did not report an orphaned job VM directory"
[[ -d "$STATE/vms/$job" ]] || fail "startup sweep removed a VM directory"
! grep -Eq 'orphaned VM directory .*(not-a-job|lark-e2e|17059)' "$STATE/out" ||
  fail "reported a directory outside the job VM name pattern, or a symlinked entry"

# An empty TART_HOME makes Tart use a relative store, so the supervisor cannot know which directory it lists.
scenario orphan-sweep-empty-home
base
mkdir -p "$STATE/vms/$job" "$HOME/.tart/vms/$job" "$STATE/cwd/vms/$job"
touch "$STATE/vms/$job/orphan"
(cd "$STATE/cwd" && TART_HOME='' run supervise) || fail "an empty TART_HOME stopped the supervisor"
! grep -q 'orphaned VM directory' "$STATE/out" || fail "reported VM storage that Tart was not using"

scenario orphan-sweep-image-name
job_shaped_image=tart-runners-base-1797355585-32813-350
mkdir "$STATE/vms/$job_shaped_image"
touch "$STATE/vms/$job_shaped_image/orphan"
TART_RUNNERS_IMAGE=$job_shaped_image run supervise || fail "an unlisted base image stopped the supervisor"
! orphan_log "$STATE/vms/$job_shaped_image" || fail "reported the configured base image as an orphan"

scenario already-built
base
run build-image || fail "existing image made build fail"
no_clone
[[ -d "$STATE/vms/$TART_RUNNERS_IMAGE" ]] || fail "existing image disappeared"

scenario built
run build-image || fail "image build failed"
awk '
  /^networksetup -setdnsservers Fixture Primary / {dns=NR}
  /^tart exec .*sudo -n \/sbin\/shutdown -h now$/ {shutdown=NR}
  END {exit !(dns && shutdown && dns<shutdown)}
' "$STATE/calls" || fail "build did not configure public DNS on the guest primary service before shutdown"
! called '^tart run .*--net-softnet' || fail "image builder did not keep SSH-compatible networking"
[[ ! -f "$STATE/unpinned-installer" ]] || fail "Homebrew installer was not fetched from an immutable commit"
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" ]] || fail "build was not renamed into place"
called '^tart exec .*sudo -n launchctl disable system/com.openssh.sshd$' ||
  fail "sshd was not disabled through the restarted guest agent"
grep -q 'brew shellenv' "$STATE/guest/.bash_profile" "$STATE/guest/.zprofile" || fail "login shells lack Homebrew"
called '^brew install chezmoi fish coreutils$' || fail "the image does not preinstall the CI job's tools"
[[ -s "$STATE/guest/Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist" &&
   -s "$STATE/guest/Library/LaunchDaemons/org.cirruslabs.tart-guest-daemon.plist" ]] ||
  fail "guest launch services were not installed"
[[ "$(grep '^launchctl [bd]' "$STATE/calls" | tail -1)" == 'launchctl bootout system/com.openssh.sshd' ]] || fail "sshd was not unloaded"
[[ "$(grep -E '^(launchctl (disable|bootout)|tar|brew|install|softwareupdate) ' "$STATE/calls" | tail -1)" == 'launchctl bootout system/com.openssh.sshd' ]] ||
  fail "sshd was not disabled after provisioning"

scenario rebuilt
base
touch "$STATE/vms/$TART_RUNNERS_IMAGE/old"
run build-image --force || fail "forced rebuild failed"
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" && ! -e "$STATE/vms/$TART_RUNNERS_IMAGE/old" ]] ||
  fail "forced rebuild did not replace the old image"

for flaky in disable-flaky bootout-lost-reply print-legacy netstat-empty; do
  scenario "$flaky"
  run build-image || fail "a transient guest exec failure broke the build"
  [[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" ]] || fail "retried build was not renamed into place"
  if [[ "$flaky" == disable-flaky ]]; then
    grep -q 'failed with status 124: stalled disabling sshd' "$STATE/out" || fail "a timed-out exec was not logged with its status and output"
    [[ "$(grep -c '^launchctl disable ' "$STATE/calls")" -eq 2 ]] || fail "disabling sshd was not retried once"
  fi
done

scenario exec-slow
TART_RUNNERS_EXEC_TIMEOUT=5 run build-image || fail "a slow command within the limit failed the build"
! grep -q 'failed with status' "$STATE/out" || fail "a command within the limit was reported as failed"

scenario bad-exec-timeout
if TART_RUNNERS_EXEC_TIMEOUT=bogus run build-image; then fail "build-image accepted a bad exec timeout"; fi
grep -q 'TART_RUNNERS_EXEC_TIMEOUT' "$STATE/out" || fail "the bad exec timeout was not named"
no_clone

scenario publish-fail
base
touch "$STATE/vms/$TART_RUNNERS_IMAGE/old"
if run build-image --force; then fail "failed image publication returned success"; fi
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" && -f "$STATE/vms/$TART_RUNNERS_IMAGE/old" ]] ||
  fail "failed publication did not restore the previous image"

for error in uncached checksum-fail clt-fail brew-fail agent-fail plist-fail dns-fail extract-fail guest-agent-missing run-exits ssh-down empty-script sshd-fail bootout-fail bootout-unrelated print-enabled print-lookalike port-open port-open-v6 netstat-fail netstat-diag exec-stuck build-signal; do
  scenario "$error"
  case "$error" in
    build-signal) terminate_at clt-started build-image ;;
    guest-agent-missing)
      if TART_RUNNERS_BOOT_TIMEOUT=5 run build-image; then fail "built an image without a working guest agent"; fi
      called '^tart exec .* true$' || fail "did not probe the restarted guest agent"
      ! called '^launchctl ' || fail "changed SSH before proving the guest agent worked"
      grep -Eq 'no guest agent after [0-9]+s \(deadline\)' "$STATE/out" || fail "agent deadline was not reported"
      ;;
    run-exits)
      if run build-image; then fail "built an image whose VM exited during boot"; fi
      grep -Eq 'tart run exited with status 3 after [0-9]+s' "$STATE/out" || fail "VM exit status was not reported"
      ;;
    empty-script)
      if run build-image; then fail "an empty provisioning payload built an image"; fi
      ! called '^tar ' || fail "extracted the runner after an empty provisioning payload"
      [[ "$(wc -l < "$STATE/boots")" -eq 1 ]] || fail "rebooted after an empty provisioning payload"
      ;;
    ssh-down)
      if TART_RUNNERS_BOOT_TIMEOUT=3 run build-image; then fail "provisioned a guest without SSH"; fi
      grep -Eq 'no guest SSH after [0-9]+s \(deadline\)' "$STATE/out" || fail "SSH deadline was not reported"
      ;;
    sshd-fail)
      if run build-image; then fail "failed build returned success"; fi
      grep -q 'failed with status 1: launchctl: disable refused' "$STATE/out" || fail "the exec failure was not logged with its status and output"
      [[ "$(grep -c '^launchctl disable ' "$STATE/calls")" -eq 2 ]] || fail "persistent failure was not retried exactly once"
      ;;
    exec-stuck)
      if TART_RUNNERS_EXEC_TIMEOUT=5 run build-image; then fail "a stuck guest command did not fail the build"; fi
      grep -q 'launchctl disable system/com.openssh.sshd failed with status 124' "$STATE/out" ||
        fail "the killed command was not logged with its status"
      ;;
    bootout-fail|bootout-unrelated|print-enabled|print-lookalike|port-open|port-open-v6|netstat-fail|netstat-diag)
      if run build-image; then fail "built an image without proving sshd off"; fi
      ! called '^tart exec .*/sbin/shutdown' || fail "shut down for publication with sshd unproven"
      grep -q 'guest SSH could not be proven disabled and not listening' "$STATE/out" || fail "failed verification was not reported"
      case "$error" in
        print-*) grep -q 'not persistently disabled' "$STATE/out" || fail "the disabled-state failure was not named" ;;
        *) grep -q 'listener on port 22' "$STATE/out" || fail "the open-port failure was not named" ;;
      esac
      ;;
    *) if run build-image; then fail "failed build returned success"; fi ;;
  esac
  [[ -z "$(ls "$STATE/vms")" ]] || fail "failed build left a VM"
  case "$error" in
    uncached) no_clone ;;
    checksum-fail)
      no_clone
      [[ -z "$(find "$HOME" -type f)" ]] || fail "bad tarball remained cached" ;;
    *) called '^tart delete ' || fail "failed build skipped cleanup" ;;
  esac
done
for path in "$WORK"/*/askpass-path; do
  [[ ! -e "$(cat "$path")" ]] || fail "SSH askpass helper survived the build"
done

echo 'OK: tart-runners'
