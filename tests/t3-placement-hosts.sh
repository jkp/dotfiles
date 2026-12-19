#!/bin/bash
# t3-placement-mcp runs at the pinned commit (.chezmoidata.yaml t3Placement) from
# ~/.local/share/t3-placement-mcp on its listed hosts only: Linux under a user systemd
# unit, macOS as a pitchfork job. Stubs stand in for mise and systemctl.
#
#   ./tests/t3-placement-hosts.sh
set -euo pipefail

# shellcheck disable=SC2046 # under a git hook, GIT_DIR and friends would point the fixture repo here
unset $(git rev-parse --local-env-vars)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
cz() { # cz <os> <hostname> [extra data JSON] -- <chezmoi args>
    local os="$1" host="$2" extra=""
    shift 2
    [ "$1" = -- ] || { extra=",$1"; shift; }
    shift
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}$extra}" "$@" </dev/null
}
unit=.config/systemd/user/t3-placement-mcp.service
script="install-t3-placement.sh"

hosts="$(cz linux none -- execute-template '{{ .t3Placement.hosts | join " " }}')"
[ -n "$hosts" ] || fail "no t3Placement hosts in .chezmoidata.yaml"
for h in $hosts; do
    cz linux "$h" -- managed --include files | grep -qx "$unit" || fail "linux $h doesn't get $unit"
    cz linux "$h" -- cat "$WORK/home/$unit" | grep -qx 'WorkingDirectory=%h/.local/share/t3-placement-mcp' ||
        fail "$h's unit doesn't run the managed install"
    cz linux "$h" -- managed --include scripts | grep -qx "$script" || fail "linux $h doesn't install t3-placement"
done
cz darwin tkol -- managed --include scripts | grep -qx "$script" || fail "tkol doesn't install t3-placement"
for machine in "darwin tkol" "linux some-box" "darwin orchestra"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if cz $machine -- managed --include files | grep -qx "$unit"; then fail "$machine gets $unit"; fi
done
for machine in "linux some-box" "darwin some-mac"; do
    # shellcheck disable=SC2086
    [ -z "$(cz $machine -- execute-template "$(cat "$HERE/run_onchange_after_$script.tmpl")")" ] || fail "unlisted $machine installs t3-placement"
done
echo "PASS: t3-placement reaches only its listed hosts"

# On tkol the pitchfork job runs the managed install.
jobs="$(cz darwin tkol -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")")"
grep -A3 '^\[daemons\.t3-placement-mcp\]' <<<"$jobs" |
    grep -qx "dir = \"$(cz darwin tkol -- execute-template '{{ .chezmoi.homeDir }}')/.local/share/t3-placement-mcp\"" ||
    fail "tkol's pitchfork job doesn't run the managed install: $jobs"
if cz darwin some-mac -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")" | grep -q t3-placement-mcp; then
    fail "an unlisted Mac runs the t3-placement job"
fi
echo "PASS: tkol's pitchfork job runs the managed install"

# The installer moves an existing install to the pin (fetching it), installs its dependencies
# and restarts the service; a pin without the same-user check never reaches the install.
origin="$WORK/origin"
git init -q -b main "$origin"
commit() { mkdir -p "$origin/src"; printf '%s\n' "$1" >"$origin/src/http-server.mjs"; git -C "$origin" add -A
    git -C "$origin" -c user.name=t -c user.email=t@t commit -qm "$1"; git -C "$origin" rev-parse HEAD; }
commit 'export function loopbackPeerUid() {}' >/dev/null
home="$WORK/installer-home"
install="$home/.local/share/t3-placement-mcp"
mkdir -p "$home/.local/bin" "$home/.local/share" "$WORK/bin"
git clone -q "$origin" "$install"
pinned="$(commit 'export function loopbackPeerUid() { return 1 }')"
unguarded="$(commit 'export const open = true')"
echo stray >"$install/src/http-server.mjs"
cat >"$home/.local/bin/mise" <<STUB
#!/bin/sh
case "\$*" in *pitchfork*) echo "pitchfork from \$PWD with \${PITCHFORK_CONFIG_DIR:-no config}" >>"$WORK/calls" ;; esac
echo "mise \$*" >>"$WORK/calls"
STUB
printf '#!/bin/sh\necho "systemctl $*" >>"%s/calls"\n' "$WORK" >"$WORK/bin/systemctl"
chmod +x "$home/.local/bin/mise" "$WORK/bin/systemctl"
run_installer() { # run_installer <os> <hostname> <rev>
    rm -f "$WORK/calls"
    cz "$1" "$2" "\"t3Placement\":{\"rev\":\"$3\"}" -- execute-template \
        "$(cat "$HERE/run_onchange_after_install-t3-placement.sh.tmpl")" >"$WORK/install.sh"
    HOME="$home" PATH="$WORK/bin:$PATH" bash "$WORK/install.sh" >"$WORK/install.out" 2>&1
}
run_installer linux orchestra "$pinned" || fail "the installer failed: $(cat "$WORK/install.out")"
[ "$(git -C "$install" rev-parse HEAD)" = "$pinned" ] || fail "the install isn't at the pin"
git -C "$install" diff --quiet || fail "the install kept a local edit"
grep -qx 'mise x -- npm ci --silent' "$WORK/calls" || fail "the installer didn't install dependencies: $(cat "$WORK/calls")"
grep -qx 'systemctl --user restart t3-placement-mcp.service' "$WORK/calls" || fail "the installer didn't restart the unit: $(cat "$WORK/calls")"
# coord runs t3-pr-watch from any cwd with whatever PATH it has; the double space shows the thread stays one argument.
rm -f "$WORK/calls"
(cd / && env -i HOME="$home" PATH=/usr/bin:/bin "$home/.local/bin/t3-pr-watch" --thread 't  1' --url u) ||
    fail "t3-pr-watch failed from / with a minimal PATH"
grep -qx "mise x -C $install -- node $install/src/t3-pr-watch.mjs --thread t  1 --url u" "$WORK/calls" ||
    fail "t3-pr-watch didn't run the install's script under its mise: $(cat "$WORK/calls")"
run_installer darwin tkol "$pinned" || fail "the installer failed on tkol: $(cat "$WORK/install.out")"
grep -qx 'mise x -- pitchfork restart t3-placement-mcp' "$WORK/calls" || fail "the installer didn't restart tkol's job: $(cat "$WORK/calls")"
grep -qx "pitchfork from / with $home/.config/pitchfork-jobs" "$WORK/calls" ||
    fail "the installer restarted tkol's job outside the supervisor's config: $(cat "$WORK/calls")"
if run_installer linux orchestra "$unguarded"; then fail "the installer accepted a pin without the same-user check"; fi
[ "$(git -C "$install" rev-parse HEAD)" = "$pinned" ] || fail "a rejected pin moved the install, so the next start runs it"
! grep -q 'restart' "$WORK/calls" 2>/dev/null || fail "the installer restarted a pin without the same-user check: $(cat "$WORK/calls")"
echo "PASS: the installer moves to the pin and restarts it; a pin without the same-user check never reaches the install"
