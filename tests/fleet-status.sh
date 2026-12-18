#!/bin/bash
# mise run fleet-status (real mise, the global file task in dot_config/mise/tasks, under a throwaway HOME, run from
# a directory that isn't a dotfiles checkout): it prints a row per coord host with the applied dotfiles commit
# resolved against origin/main in the chezmoi source, apply failures, and drift; a host in coord.hosts that never
# reported shows "no report", one without a store "no store". coord's exit 1 (drift or a failure) isn't an error;
# an unreachable store is. chezmoi, mise and coord are stubs; git and jq are real.
#
#   ./tests/fleet-status.sh
# shellcheck disable=SC2015,SC2016 # stubs are single-quoted scripts; fail exits
set -euo pipefail
# Under a git hook GIT_DIR and GIT_INDEX_FILE point at this repository: git here must not touch it.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; echo "--- output"; cat "$WORK/out"; exit 1; }

MISE="$(command -v mise)" || { echo "FAIL: mise isn't installed"; exit 1; }
command -v jq >/dev/null || { echo "FAIL: jq isn't installed"; exit 1; }
home="$WORK/home"
BIN="$home/.local/bin"
mkdir -p "$BIN" "$home/.config/mise/tasks" "$WORK/elsewhere"
cp "$HERE/dot_config/mise/tasks/executable_fleet-status" "$home/.config/mise/tasks/fleet-status"
ln -s "$("$MISE" which jq 2>/dev/null || command -v jq)" "$BIN/jq" # a real jq: under the fake HOME the mise shim for jq runs the stub mise
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
# Hosts a and b have a store, c doesn't. Only the chezmoi source's data counts, not the current directory's.
stub chezmoi '[ "$1 $2" = "--source $HOME/.local/share/chezmoi" ] || exit 1
    case "$*" in *"not \$s"*) echo "c " ;; *) echo "a b " ;; esac'
stub mise 'case "$1" in x) shift 2; exec "$@" ;; esac'
# Host a applied $OLD and has failed since. Hosts f ($OLD) and g ($TWO) applied without failing.
# Host b never reported anything. Host a drifts on hooks from d and e.
stub coord '[ -z "${STORE_DOWN:-}" ] || exit 69
    echo "{\"schema\":\"coord.status/1\",\"fleet\":{
      \"drift\":[{\"component\":\"hooks.claude\",\"values\":{\"a\":\"111\",\"d\":\"222\",\"e\":\"222\"}}],
      \"applied\":[{\"host\":\"a\",\"name\":\"dotfiles\",\"sha\":\"$OLD\",\"since\":\"2000-01-01T00:00:00.000000Z\"},
        {\"host\":\"f\",\"name\":\"dotfiles\",\"sha\":\"$OLD\",\"since\":\"2000-01-01T00:00:00.000000Z\"},
        {\"host\":\"g\",\"name\":\"dotfiles\",\"sha\":\"$TWO\",\"since\":\"2000-01-01T00:00:00.000000Z\"}],
      \"failures\":[{\"host\":\"a\",\"name\":\"dotfiles\",\"key\":\"fetch-0bad\",\"since\":\"2000-01-02T00:00:00.000000Z\"}]}}"
    exit 1'

# The chezmoi source, as dotfiles-apply leaves it: origin/main fetched, two commits past $OLD. Main got "two" a day
# ago, long enough for every host's timer to have applied it, and "three" just now.
src="$home/.local/share/chezmoi"
git init -q -b main "$src"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "old subject"
OLD="$(git -C "$src" rev-parse HEAD)"
GIT_COMMITTER_DATE="$(($(date +%s) - 86400)) +0000" git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
TWO="$(git -C "$src" rev-parse HEAD)"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m three
git clone -q --bare "$src" "$WORK/origin.git"
git -C "$src" remote add origin "$WORK/origin.git"
git -C "$src" fetch -q origin

# run_task [env...]: mise run fleet-status from a directory with no mise.toml or git checkout, with nothing of the
# real HOME in reach. Exit status in $status.
run_task() {
    status=0
    (cd "$WORK/elsewhere" && env -i PATH="$PATH" "$@" HOME="$home" OLD="$OLD" TWO="$TWO" \
        MISE_TASK_RUN_AUTO_INSTALL=false MISE_YES=1 MISE_CEILING_PATHS="$WORK" \
        "$MISE" run -q fleet-status </dev/null >"$WORK/out" 2>&1) || status=$?
}

run_task
[[ $status -eq 0 ]] || fail "coord's exit 1 for drift or a failure was an error"
grep -q "^a .*${OLD:0:12} old subject (.* ago, 2 behind main).*FAILING dotfiles=fetch-0bad.*hooks.claude" "$WORK/out" ||
    fail "a's row didn't show its commit, how far it is behind main, its failure and its drift"
grep -q "^a .*STALE" "$WORK/out" && fail "a failing host was shown stale instead"
grep -q "^f .*(.* ago, 2 behind main) *STALE behind since 24h ago" "$WORK/out" ||
    fail "a host still lacking a commit main got long ago wasn't shown stale since that commit reached main"
grep -q "^g .*(.* ago, 1 behind main) *OK" "$WORK/out" || fail "a host lacking only a commit main just got wasn't OK"
grep -q "^b .*no report.*OK" "$WORK/out" || fail "a host that never reported had no row"
grep -q "^d .*hooks.claude" "$WORK/out" && fail "d, which shares the common value, was shown drifting"
grep -q "^c .*no store" "$WORK/out" || fail "a host without a store had no row"

run_task STORE_DOWN=1
[[ $status -ne 0 ]] && grep -q unreachable "$WORK/out" || fail "an unreachable store wasn't an error"
echo "PASS: fleet-status runs from any directory and shows a row per host, including ones that never reported or have no store"
