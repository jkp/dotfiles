#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_tart-runners"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export TEST_PAT="keychain-canary-$RANDOM" TEST_JIT="jit-canary-$RANDOM"
export TART_RUNNERS_REPOS='fixtures/quiet fixtures/wants-runner'
export TART_RUNNERS_IMAGE='fixture-base' TART_RUNNERS_ITERATIONS=1
export TART_RUNNERS_POLL_INTERVAL=15 TART_RUNNERS_BOOT_TIMEOUT=25
export TART_RUNNERS_IDLE_TIMEOUT=10 TART_RUNNERS_HARD_TIMEOUT=12 TART_RUNNERS_MAX_VMS=2
export TART_RUNNERS_CPUS=3 TART_RUNNERS_MEMORY_MB=6144
export PATH="$WORK/bin:$PATH"

mkdir "$WORK/bin"
jq_bin=$(type -aP jq | awk '$0 !~ /\/mise\/shims\// && !found {print; found=1}')
[[ -n "$jq_bin" ]] || { echo 'FAIL: jq is required'; exit 1; }
ln -s "$jq_bin" "$WORK/bin/jq"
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
  security)
    [[ "$MODE" != missing-key ]] || exit 44
    printf '%s\n' "$TEST_PAT"
    ;;
  sleep)
    if [[ "$1" == 15 ]]; then exec /bin/sleep 0.02; fi
    exec /bin/sleep "$@"
    ;;
  tart)
    case "$1" in
      list)
        case "$*" in
          *'--source oci'*) [[ "$MODE" == uncached ]] || printf '%s\n' "$VANILLA" ;;
          *'--format json'*)
            if [[ "$MODE" == capacity && ! -f "$STATE/capacity" ]]; then
              touch "$STATE/capacity"
              printf '[{"State":"running"},{"State":"running"}]\n'
            else
              printf '[{"State":"running"},{"State":"stopped"}]\n'
            fi ;;
          *) ls "$STATE/vms" ;;
        esac ;;
      clone) test -e "$STATE/vms/$2" || [[ "$2" == "$VANILLA" ]]; mkdir "$STATE/vms/$3" ;;
      set) test -d "$STATE/vms/$2"; [[ "$*" == *'--cpu 3'* && "$*" == *'--memory 6144'* ]] ;;
      run)
        name=${!#}
        if [[ "$name" == *-build-* ]]; then
          trap 'exit 0' TERM
          printf '%s\n' "$name" >> "$STATE/boots"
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
      delete) rm -rf "$STATE/vms/${2:?}" ;;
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
          -i) cat > "$STATE/exec.stdin" ;;
          *)
            if [[ "$2" == *-build-* ]]; then
              [[ "$(wc -l < "$STATE/boots")" -eq 2 ]] || exit 1
              case "$3" in
                true) [[ "$MODE" != guest-agent-missing ]] || exit 1; touch "$STATE/agent-ready" ;;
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
            if [[ "${3:-}" == true ]]; then exit 0; fi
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
    code=200 body='{}'
    case "$method:$path" in
      GET:*/actions/runs\?*)
        body='{"workflow_runs":[]}'
        if [[ "$path" == */wants-runner/*status=queued* ]]; then
          if [[ "$MODE" == capacity && "$input" == *'If-None-Match: "fixture"'* ]]; then
            code=304
            touch "$STATE/revalidated"
          elif [[ "$MODE" != no-demand ]]; then
            body='{"workflow_runs":[{"id":123}]}'
          else
            body='{"workflow_runs":[{"id":456}]}'
          fi
        fi ;;
      GET:*/runs/123/jobs*) body='{"jobs":[{"status":"queued","labels":["ARM64","jkp-personal"]}]}' ;;
      GET:*/runs/456/jobs*) body='{"jobs":[{"status":"queued","labels":["other"]},{"status":"in_progress","labels":["jkp-personal"]}]}' ;;
      POST:*/wants-runner/actions/runners/generate-jitconfig)
        printf '%s\n' "$payload" > "$STATE/jit-request"
        code=201
        body="{\"runner\":{\"id\":789},\"encoded_jit_config\":\"$TEST_JIT\"}" ;;
      GET:*/wants-runner/actions/runners/789)
        if [[ "$MODE" == idle ]]; then body='{"busy":false}'; else body='{"busy":true}'; fi ;;
      DELETE:*/wants-runner/actions/runners/789) code=404 ;;
      *) exit 93 ;;
    esac
    printf 'HTTP/2 %s\r\netag: "fixture"\r\n\r\n' "$code" > "$headers"
    if [[ "$code" != 304 ]]; then printf '%s\n' "$body" > "$output"; fi
    printf '%s' "$code"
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
      true) : ;;
      *'bash -s'*)
        # Redirect Apple's fixed softwareupdate marker into the fake guest.
        sed "s|/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress|$STATE/clt-marker|g" > "$STATE/guest.sh"
        exec /bin/bash "$STATE/guest.sh" ;;
      'sudo -n /sbin/shutdown -h now')
        set -- "$STATE"/pid-*-build-*
        shutdown_guest "$1" ;;
      *launchctl*) exit 1 ;;
      *) exec /bin/bash -c "$last" ;;
    esac
    ;;
  sudo)
    [[ "$1" != -n ]] || shift
    case "$1" in softwareupdate|install|launchctl) exec "$@" ;; *) exit 95 ;; esac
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
  brew) [[ "$1" == install && "$MODE" != agent-fail ]] ;;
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
      disable) [[ "$MODE" != sshd-fail ]] || exit 1; touch "$STATE/sshd-disabled" ;;
      bootout) [[ -f "$STATE/sshd-disabled" && "$MODE" != bootout-fail ]] || exit 1; touch "$STATE/sshd-unloaded" ;;
      *) exit 97 ;;
    esac ;;
  *) exit 98 ;;
esac
STUB
chmod +x "$WORK/bin/tool"
for cmd in security sleep tart curl shasum ssh sudo softwareupdate xcode-select brew install tar launchctl; do
  ln -s tool "$WORK/bin/$cmd"
done

export VANILLA='ghcr.io/cirruslabs/macos-sequoia-vanilla@sha256:57a83b1b52f928f5b11b0963927178fd6c4cac52c315279f227c27cc5ab81587'
export MODE STATE HOME
fail() { printf 'FAIL (%s): %s\n' "$MODE" "$*" >&2; cat "$STATE/out" "$STATE/calls" >&2; exit 1; }
scenario() {
  MODE=$1 STATE="$WORK/$1"
  HOME="$STATE/home"
  mkdir -p "$STATE/vms" "$STATE/guest" "$HOME"
  : > "$STATE/calls"
}
run() { bash "$BIN" "$@" > "$STATE/out" 2>&1; }
called() { grep -Eq "$1" "$STATE/calls"; }
no_clone() { ! called '^tart clone ' || fail "cloned without capacity or demand"; }
check_cleanup() {
  called '^tart stop .*tart-wants-runner-' || fail "VM was not stopped"
  called '^tart delete tart-wants-runner-' || fail "VM was not deleted"
  local vm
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
run supervise || fail "missing keychain item caused a crash"
! called '^(tart|curl) ' || fail "accessed Tart or GitHub without a PAT"
grep -q 'no keychain item .*; idling' "$STATE/out" || fail "missing keychain item was not reported"

scenario missing-image
run supervise || fail "missing image caused a crash"
! called '^curl ' || fail "contacted GitHub without an image"
grep -q 'run tart-runners build-image' "$STATE/out" || fail "missing image was not reported"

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
  jq -e '.runner_group_id == 1 and .work_folder == "_work" and
    (.labels | sort) == (["self-hosted","macOS","ARM64","jkp-personal"] | sort)' "$STATE/jit-request" >/dev/null ||
    fail "JIT registration did not request the runner group and job labels"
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

scenario already-built
base
run build-image || fail "existing image made build fail"
no_clone
[[ -d "$STATE/vms/$TART_RUNNERS_IMAGE" ]] || fail "existing image disappeared"

scenario built
run build-image || fail "image build failed"
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" ]] || fail "build was not renamed into place"
called '^tart exec .*sudo -n launchctl disable system/com.openssh.sshd$' ||
  fail "sshd was not disabled through the restarted guest agent"
grep -q 'brew shellenv' "$STATE/guest/.bash_profile" "$STATE/guest/.zprofile" || fail "login shells lack Homebrew"
[[ -s "$STATE/guest/Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist" &&
   -s "$STATE/guest/Library/LaunchDaemons/org.cirruslabs.tart-guest-daemon.plist" ]] ||
  fail "guest launch services were not installed"
[[ "$(grep '^launchctl ' "$STATE/calls" | tail -1)" == 'launchctl bootout system/com.openssh.sshd' ]] || fail "sshd was not unloaded"
[[ "$(grep -E '^(launchctl|tar|brew|install|softwareupdate) ' "$STATE/calls" | tail -1)" == 'launchctl bootout system/com.openssh.sshd' ]] ||
  fail "sshd was not disabled after provisioning"

scenario rebuilt
base
touch "$STATE/vms/$TART_RUNNERS_IMAGE/old"
run build-image --force || fail "forced rebuild failed"
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" && ! -e "$STATE/vms/$TART_RUNNERS_IMAGE/old" ]] ||
  fail "forced rebuild did not replace the old image"

scenario publish-fail
base
touch "$STATE/vms/$TART_RUNNERS_IMAGE/old"
if run build-image --force; then fail "failed image publication returned success"; fi
[[ "$(ls "$STATE/vms")" == "$TART_RUNNERS_IMAGE" && -f "$STATE/vms/$TART_RUNNERS_IMAGE/old" ]] ||
  fail "failed publication did not restore the previous image"

for error in uncached checksum-fail clt-fail brew-fail agent-fail plist-fail extract-fail guest-agent-missing sshd-fail bootout-fail build-signal; do
  scenario "$error"
  case "$error" in
    build-signal) terminate_at clt-started build-image ;;
    guest-agent-missing)
      if TART_RUNNERS_BOOT_TIMEOUT=5 run build-image; then fail "built an image without a working guest agent"; fi
      called '^tart exec .* true$' || fail "did not probe the restarted guest agent"
      ! called '^launchctl ' || fail "changed SSH before proving the guest agent worked"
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
