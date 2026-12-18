#!/bin/bash
# mise run fleet-status (real mise, this repo's mise.toml run from a scratch git checkout): it prints a row per
# coord host with the applied dotfiles commit resolved against origin/main, apply failures, and drift; a host in
# coord.hosts that never reported shows "no report", one without a store "no store". coord's exit 1 (drift or a
# failure) isn't an error; an unreachable store is. chezmoi, mise and coord are stubs; git and jq are real.
#
#   ./tests/fleet-status.sh
# shellcheck disable=SC2015,SC2016 # stubs are single-quoted scripts; fail exits
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; echo "--- output"; cat "$WORK/out"; exit 1; }

MISE="$(command -v mise)" || { echo "FAIL: mise isn't installed"; exit 1; }
command -v jq >/dev/null || { echo "FAIL: jq isn't installed"; exit 1; }
BIN="$WORK/home/.local/bin"
mkdir -p "$BIN"
ln -s "$("$MISE" which jq 2>/dev/null || command -v jq)" "$BIN/jq" # a real jq: under the fake HOME the mise shim for jq runs the stub mise
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
# Hosts a and b have a store, c doesn't.
stub chezmoi 'case "$*" in *"not \$s"*) echo "c " ;; *) echo "a b " ;; esac'
stub mise 'case "$1" in x) shift 2; exec "$@" ;; esac'
# a applied $OLD and failed since; b never reported anything; a drifts on hooks from d and e.
stub coord '[ -z "${STORE_DOWN:-}" ] || exit 69
    echo "{\"schema\":\"coord.status/1\",\"fleet\":{
      \"drift\":[{\"component\":\"hooks.claude\",\"values\":{\"a\":\"111\",\"d\":\"222\",\"e\":\"222\"}}],
      \"applied\":[{\"host\":\"a\",\"name\":\"dotfiles\",\"sha\":\"$OLD\",\"since\":\"2000-01-01T00:00:00.000000Z\"}],
      \"failures\":[{\"host\":\"a\",\"name\":\"dotfiles\",\"key\":\"fetch-0bad\",\"since\":\"2000-01-02T00:00:00.000000Z\"}]}}"
    exit 1'

repo="$WORK/repo"
git init -q -b main "$repo"
cp "$HERE/mise.toml" "$repo/"
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "old subject"
OLD="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m three
git clone -q --bare "$repo" "$WORK/origin.git"
git -C "$repo" remote add origin "$WORK/origin.git"

# run_task [env...]: mise run fleet-status. Exit status in $status.
run_task() {
    status=0
    (cd "$repo" && env "$@" HOME="$WORK/home" OLD="$OLD" \
        MISE_TRUSTED_CONFIG_PATHS="$repo" MISE_TASK_RUN_AUTO_INSTALL=false MISE_YES=1 \
        "$MISE" run -q fleet-status </dev/null >"$WORK/out" 2>&1) || status=$?
}

run_task
[[ $status -eq 0 ]] || fail "coord's exit 1 for drift or a failure was an error"
grep -q "^a .*${OLD:0:12} old subject (.* ago, 2 behind main).*FAILING dotfiles=fetch-0bad.*hooks.claude" "$WORK/out" ||
    fail "a's row didn't show its commit, how far it is behind main, its failure and its drift"
grep -q "^b .*no report.*OK" "$WORK/out" || fail "a host that never reported had no row"
grep -q "^d .*hooks.claude" "$WORK/out" && fail "d, which shares the common value, was shown drifting"
grep -q "^c .*no store" "$WORK/out" || fail "a host without a store had no row"

run_task STORE_DOWN=1
[[ $status -ne 0 ]] && grep -q unreachable "$WORK/out" || fail "an unreachable store wasn't an error"
echo "PASS: fleet-status shows a row per host, including ones that never reported or have no store"
