#!/bin/bash
set -euo pipefail
unset $(git rev-parse --local-env-vars)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

mkdir -p "$WORK/src" "$WORK/home"
cp "$HERE"/run_before_*scratch-guard* "$HERE"/symlink_dot_tart* "$WORK/src/"
printf 'scratch:\n  testhost: [tart]\n' > "$WORK/src/.chezmoidata.yaml"
apply() {
  chezmoi --source "$WORK/src" --destination "$WORK/home" --config "$WORK/c.toml" \
    --persistent-state "$WORK/s.db" --no-tty --force \
    --override-data '{"chezmoi":{"os":"darwin","hostname":"testhost"}}' apply </dev/null > "$WORK/out" 2>&1
}

mkdir "$WORK/home/.tart"; echo db > "$WORK/home/.tart/vm"
apply && fail "apply went ahead over a real ~/.tart"
[ "$(cat "$WORK/home/.tart/vm" 2>/dev/null)" = db ] || fail "~/.tart's data is gone"
grep -q 'move it to /Volumes/Scratch/tart first' "$WORK/out" || fail "no move-it-first message: $(cat "$WORK/out")"
[ ! -L "$WORK/home/.tart" ] || fail "applied a symlink although the apply was refused"
echo "PASS: a real ~/.tart stops the apply with its data intact"

rm -rf "$WORK/home/.tart"
apply || fail "apply with nothing in the way failed: $(cat "$WORK/out")"
[ "$(readlink "$WORK/home/.tart")" = /Volumes/Scratch/tart ] || fail "~/.tart isn't linked to Scratch"
apply || fail "apply over the symlinks themselves failed: $(cat "$WORK/out")"
echo "PASS: with nothing in the way, it is linked to Scratch, and reapplying is fine"

echo "OK: scratch-guard"
