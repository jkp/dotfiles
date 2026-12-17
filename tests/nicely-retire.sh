#!/bin/bash
# A supervised nicely server moves to a new pin at its next idle moment, never by a restart
# that would drop busy tasks' grants. Stubs stand in for mise and systemctl.
#
#   ./tests/nicely-retire.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
SCRIPT="$HERE/run_onchange_after_restart-supervised-nicely.sh.tmpl"

host="$(sed -n '/^nicely:/,/^[^ ]/{/^  supervised:/,/^  [a-z]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p;}' "$HERE/.chezmoidata.yaml" | head -1)"
[ -n "$host" ] || fail "no nicely.supervised host in .chezmoidata.yaml"
chezmoi --source "$HERE" --config "$WORK/none.toml" execute-template \
    --override-data "{\"chezmoi\":{\"os\":\"linux\",\"hostname\":\"$host\"}}" <"$SCRIPT" >"$WORK/hook.sh"

mkdir "$WORK/bin"
# `mise x ... -- nicely retire` exits $RETIRE_RC; everything else succeeds.
printf '#!/bin/bash\necho "mise $*" >>"%s/calls"\n[[ "$1" == x ]] && exit "$RETIRE_RC"\nexit 0\n' "$WORK" >"$WORK/bin/mise"
printf '#!/bin/bash\necho "systemctl $*" >>"%s/calls"\n' "$WORK" >"$WORK/bin/systemctl"
chmod +x "$WORK/bin/"*

run() { # run <retire exit code>; sets rc and out
    : >"$WORK/calls"
    rc=0
    out="$(PATH="$WORK/bin:$PATH" RETIRE_RC="$1" bash "$WORK/hook.sh" 2>&1)" || rc=$?
}

for r in 0 76; do
    run "$r"
    [ "$rc" = 0 ] || fail "retire exit $r: hook exits $rc ($out)"
    grep -q 'retire --when-idle' "$WORK/calls" || fail "retire exit $r: hook never asks the server to retire"
    if grep -q '^systemctl' "$WORK/calls"; then fail "retire exit $r: hook restarts the server"; fi
done
grep -q 'next restart' <<<"$out" || fail "an old server's exit 76 goes unexplained"

run 70
[ "$rc" != 0 ] || fail "a failed retire (exit 70) passes"
if grep -q '^systemctl' "$WORK/calls"; then fail "a failed retire restarts the server"; fi

echo "PASS: the supervised nicely hook retires when idle and never restarts the server"
