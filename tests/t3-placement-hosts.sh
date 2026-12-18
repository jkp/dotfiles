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
script=install-t3-placement.sh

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

# On tkol the pitchfork job runs the managed install, and a pin bump restarts the supervisor
# only after the install: the loader's hash covers the pin and it runs after the installer.
jobs="$(cz darwin tkol -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")")"
grep -A3 '^\[daemons\.t3-placement-mcp\]' <<<"$jobs" |
    grep -qx "dir = \"$(cz darwin tkol -- execute-template '{{ .chezmoi.homeDir }}')/.local/share/t3-placement-mcp\"" ||
    fail "tkol's pitchfork job doesn't run the managed install: $jobs"
if cz darwin some-mac -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")" | grep -q t3-placement-mcp; then
    fail "an unlisted Mac runs the t3-placement job"
fi
loader="$HERE/run_onchange_after_load-pitchfork.sh.tmpl"
[ "$(cz darwin tkol -- managed --include scripts | grep -nx "$script" | cut -d: -f1)" -lt \
  "$(cz darwin tkol -- managed --include scripts | grep -nx load-pitchfork.sh | cut -d: -f1)" ] ||
    fail "$script runs after load-pitchfork, so pitchfork restarts onto the old install"
before="$(cz darwin tkol -- execute-template "$(cat "$loader")")"
after="$(cz darwin tkol '"t3Placement":{"rev":"0000000000000000000000000000000000000000"}' -- execute-template "$(cat "$loader")")"
[ "$before" != "$after" ] || fail "a t3-placement pin bump leaves load-pitchfork unchanged, so pitchfork never restarts it"
echo "PASS: tkol's job runs the managed install, and a pin bump restarts it after the install"

# The Linux installer moves an existing install to the pin (fetching it), installs its
# dependencies and restarts the unit; a pin without the same-user check starts nothing.
origin="$WORK/origin"
git init -q -b main "$origin"
commit() { mkdir -p "$origin/src"; printf '%s\n' "$1" >"$origin/src/http-server.mjs"; git -C "$origin" add -A
    git -C "$origin" -c user.name=t -c user.email=t@t commit -qm "$1"; git -C "$origin" rev-parse HEAD; }
commit 'export function loopbackPeerUid() {}' >/dev/null
home="$WORK/installer-home"
mkdir -p "$home/.local/bin" "$home/.local/share" "$WORK/bin"
git clone -q "$origin" "$home/.local/share/t3-placement-mcp"
pinned="$(commit 'export function loopbackPeerUid() { return 1 }')"
unguarded="$(commit 'export const open = true')"
echo stray >"$home/.local/share/t3-placement-mcp/src/http-server.mjs"
for tool in mise systemctl; do
    printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\n' "$tool" "$WORK" >"$WORK/bin/$tool"
done
mv "$WORK/bin/mise" "$home/.local/bin/mise"
chmod +x "$home/.local/bin/mise" "$WORK/bin/systemctl"
run_installer() { # run_installer <rev>
    rm -f "$WORK/calls"
    cz linux orchestra "\"t3Placement\":{\"rev\":\"$1\"}" -- execute-template \
        "$(cat "$HERE/run_onchange_after_install-t3-placement.sh.tmpl")" >"$WORK/install.sh"
    HOME="$home" PATH="$WORK/bin:$PATH" bash "$WORK/install.sh" >"$WORK/install.out" 2>&1
}
run_installer "$pinned" || fail "the installer failed: $(cat "$WORK/install.out")"
[ "$(git -C "$home/.local/share/t3-placement-mcp" rev-parse HEAD)" = "$pinned" ] || fail "the install isn't at the pin"
git -C "$home/.local/share/t3-placement-mcp" diff --quiet || fail "the install kept a local edit"
grep -qx 'mise x -- npm ci --silent' "$WORK/calls" || fail "the installer didn't install dependencies: $(cat "$WORK/calls")"
grep -qx 'systemctl --user restart t3-placement-mcp.service' "$WORK/calls" || fail "the installer didn't restart the unit: $(cat "$WORK/calls")"
if run_installer "$unguarded"; then fail "the installer accepted a pin without the same-user check"; fi
! grep -q '^systemctl' "$WORK/calls" 2>/dev/null || fail "the installer restarted a pin without the same-user check: $(cat "$WORK/calls")"
echo "PASS: the installer moves to the pin and restarts it only with the same-user check"
