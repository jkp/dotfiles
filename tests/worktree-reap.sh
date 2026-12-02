#!/bin/bash
# worktree-reap: fast-forwards the checkout to origin/main, then runs that
# checkout's own reaper. Refuses to reap with code it could not update.
#
#   ./tests/worktree-reap.sh
set -euo pipefail
# Run from a git hook, GIT_DIR and GIT_INDEX_FILE point at this repository;
# the fixtures below must never write there.
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_worktree-reap"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }

# origin with a reaper that records which version ran and with what arguments.
g init -q --bare "$WORK/origin.git"
g clone -q "$WORK/origin.git" "$WORK/seed" 2>/dev/null
mkdir -p "$WORK/seed/scripts/worktree"
reaper() { printf '#!/bin/bash\necho "%s $*" >> "$REAP_CALLS"\n' "$1" > "$WORK/seed/scripts/worktree/reap.sh"; }
reaper old
g -C "$WORK/seed" add -A && g -C "$WORK/seed" commit -qm old && g -C "$WORK/seed" push -q origin main
g clone -q "$WORK/origin.git" "$WORK/checkout"
reaper new
# verity's setup:slim, standing in: records where it ran; a SLIM_VETO file there makes it refuse.
mkdir -p "$WORK/seed/scripts/setup"
printf '#!/bin/bash\n[ ! -e SLIM_VETO ] || { echo "Live Pitchfork process; stop services first" >&2; exit 1; }\necho "$PWD $*" >> "$SLIM_CALLS"\n' > "$WORK/seed/scripts/setup/slim.sh"
g -C "$WORK/seed" add -A && g -C "$WORK/seed" commit -qm new && g -C "$WORK/seed" push -q origin main

export REAP_CALLS="$WORK/calls" SLIM_CALLS="$WORK/slims" WORKTREE_REAP_LOCK="$WORK/lock"
run() { "$BIN" "$WORK/checkout" >"$WORK/out" 2>&1; }

# A stale checkout is updated first, and the updated reaper runs.
run || fail "stale checkout: $(cat "$WORK/out")"
[ "$(cat "$REAP_CALLS")" = "new --execute --idle-days 3" ] || fail "expected the new reaper with --execute --idle-days 3, got: $(cat "$REAP_CALLS")"

# Idle worktrees give back their dependencies through the checkout's own slim;
# the checkout itself, recently used worktrees and already-slim ones are left alone.
day_ago=$(( $(date +%s) - 90000 ))
add_wt() {
  GIT_COMMITTER_DATE="@$2 +0000" g -C "$WORK/checkout" worktree add -q --detach "$WORK/wt-$1"
  touch -t "$(date -r "$2" +%Y%m%d%H%M.%S)" "$(g -C "$WORK/wt-$1" rev-parse --git-dir)/index"
  [ -z "$3" ] || mkdir -p "$WORK/wt-$1/$3"
}
add_wt idle "$day_ago" apps/web/node_modules
add_wt idle-venv "$day_ago" apps/api/.venv
add_wt busy "$(date +%s)" apps/web/node_modules
add_wt slim "$day_ago" ""
add_wt kept-venv "$day_ago" tools/repo-scripts/.venv
add_wt vetoed "$day_ago" apps/web/node_modules
touch "$WORK/wt-vetoed/SLIM_VETO"
mkdir -p "$WORK/checkout/apps/web/node_modules"
: > "$SLIM_CALLS"
run || fail "a slim veto failed the run: $(cat "$WORK/out")"
[ "$(sort "$SLIM_CALLS")" = "$(printf '%s --offline\n' "$(cd "$WORK/wt-idle" && pwd -P)" "$(cd "$WORK/wt-idle-venv" && pwd -P)" | sort)" ] ||
  fail "slimmed the wrong worktrees: $(cat "$SLIM_CALLS")"
grep -qF "Slimmed 2 idle worktree(s)" "$WORK/out" || fail "no slim summary: $(cat "$WORK/out")"
grep -qF "Kept wt-vetoed's dependencies: Live Pitchfork process; stop services first" "$WORK/out" || fail "veto reason not logged: $(cat "$WORK/out")"
for n in idle idle-venv busy slim kept-venv vetoed; do g -C "$WORK/checkout" worktree remove --force "$WORK/wt-$n"; done
rm -rf "$WORK/checkout/apps"

# Off main: no reap.
: > "$REAP_CALLS"
g -C "$WORK/checkout" switch -qc topic
run && fail "reaped while off main"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran while off main"
grep -q 'not on main' "$WORK/out" || fail "off-main reason missing: $(cat "$WORK/out")"
g -C "$WORK/checkout" switch -q main

# main diverged from origin/main: no reap with code it can't update.
g -C "$WORK/checkout" commit -q --allow-empty -m local
g -C "$WORK/seed" commit -q --allow-empty -m upstream && g -C "$WORK/seed" push -q origin main
run && fail "reaped with a diverged main"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran with a diverged main"
g -C "$WORK/checkout" reset -q --hard origin/main

# An overlapping run is skipped, not doubled.
mkdir "$WORKTREE_REAP_LOCK"
run || fail "locked run should exit cleanly: $(cat "$WORK/out")"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran while another run held the lock"
rmdir "$WORKTREE_REAP_LOCK"

# The lock is released after a run.
run || fail "normal run: $(cat "$WORK/out")"
[ ! -e "$WORKTREE_REAP_LOCK" ] || fail "lock left behind"

# A failed removal is named on the last line, where the failure notification reads it.
printf '#!/bin/bash\necho "  ⚠️  rm.sh failed for wt-a"\necho "  ⚠️  rm.sh failed for wt-b"\necho summary\nexit 1\n' > "$WORK/checkout/scripts/worktree/reap.sh"
g -C "$WORK/checkout" update-index --assume-unchanged scripts/worktree/reap.sh
run && fail "a failed reap exited 0"
[ "$(tail -1 "$WORK/out")" = "Could not remove: wt-a wt-b" ] || fail "last line doesn't name the failures: $(tail -3 "$WORK/out")"

echo "OK: worktree-reap"
