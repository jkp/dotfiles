#!/bin/bash
# coord-reconciler runs on every coord host with a store: Linux under a user systemd unit, tkol as a
# pitchfork job, both at the coord pin.
#
#   ./tests/coord-reconciler-hosts.sh
# shellcheck disable=SC2016 # chezmoi templates are single-quoted
set -euo pipefail

# shellcheck disable=SC2046 # under a git hook, GIT_DIR and friends would point chezmoi elsewhere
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
unit=.config/systemd/user/coord-reconciler.service
script=coord-reconciler.sh
starts() { [ -n "$(cz "$@" -- execute-template "$(cat "$HERE/run_onchange_after_$script.tmpl")")" ]; }

# Each Linux store host runs the same binary tkol's pitchfork job does.
tkol="$(cz darwin tkol -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")" |
    grep -A1 '^\[daemons\.coord-reconciler\]' | sed -n 's/^run = "\(.*\)"$/\1/p')"
[ -n "$tkol" ] || fail "tkol has no coord-reconciler job"
home="$(cz linux none -- execute-template '{{ .chezmoi.homeDir }}')"
hosts="$(cz linux none -- execute-template '{{ range $h, $store := .coord.hosts }}{{ if $store }}{{ $h }} {{ end }}{{ end }}')"
for h in $hosts; do
    [ "$h" = tkol ] && continue
    starts linux "$h" || fail "linux $h doesn't start coord-reconciler"
    run="$(cz linux "$h" -- cat "$WORK/home/$unit" | sed -n 's/^ExecStart=//p')"
    [ "${run/\%h/$home}" = "$tkol" ] || fail "$h runs '$run', not tkol's '$tkol'"
done
nostore='"coord":{"hosts":{"orchestra":false}}'
for machine in "darwin tkol" "linux some-box"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if cz $machine -- managed --include files | grep -qx "$unit" || starts $machine; then fail "$machine gets coord-reconciler's unit"; fi
done
if cz linux orchestra "$nostore" -- managed --include files | grep -qx "$unit" || starts linux orchestra "$nostore"; then
    fail "a coord host without a store gets coord-reconciler's unit"
fi
echo "PASS: coord-reconciler runs the pinned coord on every Linux coord host with a store, and nowhere else"
