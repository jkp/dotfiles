#!/bin/bash
# t3-placement's user systemd unit is opt-in by hostname in .chezmoidata.yaml
# (t3Placement): a listed Linux host gets it, running from its own checkout; no
# other machine does.
#
#   ./tests/t3-placement-hosts.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
cz() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" "${@:3}" </dev/null
}
unit=.config/systemd/user/t3-placement-mcp.service

hosts="$(sed -n '/^t3Placement:/,/^[^ ]/s/^  \([A-Za-z0-9.-]*\):.*/\1/p' "$HERE/.chezmoidata.yaml")"
[ -n "$hosts" ] || fail "no t3Placement hosts in .chezmoidata.yaml"
for h in $hosts; do
    cz linux "$h" managed --include files | grep -qx "$unit" || fail "linux $h doesn't get $unit"
    checkout="$(sed -n "/^t3Placement:/,/^[^ ]/s/^  $h: *//p" "$HERE/.chezmoidata.yaml")"
    cz linux "$h" cat "$WORK/home/$unit" | grep -qx "WorkingDirectory=%h/$checkout" || fail "$h's unit doesn't run from $checkout"
    cz linux "$h" managed --include scripts | grep -q t3-placement-service || fail "linux $h doesn't start the unit"
done
for machine in "darwin tkol" "linux some-box" "darwin orchestra"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if cz $machine managed --include files | grep -qx "$unit"; then fail "$machine gets $unit"; fi
done

echo "PASS: t3-placement's unit reaches only its listed Linux hosts"
