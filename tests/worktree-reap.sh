#!/bin/bash
set -euo pipefail
# Constraint: under a git hook GIT_DIR and GIT_INDEX_FILE point at this repository, which git here must not touch.
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_worktree-reap"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }

g init -q --bare "$WORK/origin.git"
g clone -q "$WORK/origin.git" "$WORK/seed" 2>/dev/null
mkdir -p "$WORK/seed/scripts/worktree"
reaper() { printf '#!/bin/bash\necho "%s $*" >> "$REAP_CALLS"\n' "$1" > "$WORK/seed/scripts/worktree/reap.sh"; }
reaper old
g -C "$WORK/seed" add -A && g -C "$WORK/seed" commit -qm old && g -C "$WORK/seed" push -q origin main
g clone -q "$WORK/origin.git" "$WORK/checkout"
reaper new
mkdir -p "$WORK/seed/scripts/setup"
printf '#!/bin/bash\n[ ! -e SLIM_VETO ] || { echo "Live Pitchfork process; stop services first" >&2; exit 1; }\necho "$PWD $*" >> "$SLIM_CALLS"\n' > "$WORK/seed/scripts/setup/slim.sh"
g -C "$WORK/seed" add -A && g -C "$WORK/seed" commit -qm new && g -C "$WORK/seed" push -q origin main

export REAP_CALLS="$WORK/calls" SLIM_CALLS="$WORK/slims" WORKTREE_REAP_LOCK="$WORK/lock"
run() { "$BIN" "$WORK/checkout" >"$WORK/out" 2>&1; }

run || fail "stale checkout: $(cat "$WORK/out")"
[ "$(cat "$REAP_CALLS")" = "new --execute --idle-days 3" ] || fail "expected the new reaper with --execute --idle-days 3, got: $(cat "$REAP_CALLS")"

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

: > "$REAP_CALLS"
g -C "$WORK/checkout" switch -qc topic
run && fail "reaped while off main"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran while off main"
grep -q 'not on main' "$WORK/out" || fail "off-main reason missing: $(cat "$WORK/out")"
g -C "$WORK/checkout" switch -q main

g -C "$WORK/checkout" commit -q --allow-empty -m local
g -C "$WORK/seed" commit -q --allow-empty -m upstream && g -C "$WORK/seed" push -q origin main
run && fail "reaped with a diverged main"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran with a diverged main"
g -C "$WORK/checkout" reset -q --hard origin/main

mkdir "$WORKTREE_REAP_LOCK"
run || fail "locked run should exit cleanly: $(cat "$WORK/out")"
[ ! -s "$REAP_CALLS" ] || fail "reaper ran while another run held the lock"
rmdir "$WORKTREE_REAP_LOCK"

run || fail "normal run: $(cat "$WORK/out")"
[ ! -e "$WORKTREE_REAP_LOCK" ] || fail "lock left behind"

printf '#!/bin/bash\necho "  ⚠️  rm.sh failed for wt-a"\necho "  ⚠️  rm.sh failed for wt-b"\necho summary\nexit 1\n' > "$WORK/checkout/scripts/worktree/reap.sh"
g -C "$WORK/checkout" update-index --assume-unchanged scripts/worktree/reap.sh
run && fail "a failed reap exited 0"
[ "$(tail -1 "$WORK/out")" = "Could not remove: wt-a wt-b" ] || fail "last line doesn't name the failures: $(tail -3 "$WORK/out")"

echo "OK: worktree-reap"
