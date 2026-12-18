#!/bin/bash
# worktree-sweep: archives then removes idle git worktrees that no T3 Code
# thread owns, in the repositories T3 knows about. T3 records projects and
# threads in statev2.sqlite; a thread is "settled" once it's finished. Kept:
# anything a thread owns, anything locked, recently used, open in a process,
# behind an open PR, or holding a kept checkout inside its folder.
#
#   ./tests/worktree-sweep.sh
set -euo pipefail
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_worktree-sweep"
WORK="$(cd "$(mktemp -d)" && pwd -P)"
sleeper=""
trap '[ -z "$sleeper" ] || { kill "$sleeper"; wait "$sleeper" || true; } 2>/dev/null; rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
# git with a throwaway identity, so fixture commits work on any machine.
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }

export HOME="$WORK/home"
mkdir -p "$HOME/.t3/userdata" "$WORK/bin"
db="$HOME/.t3/userdata/statev2.sqlite"
sqlite3 "$db" <<'SQL'
CREATE TABLE projection_projects (project_id, workspace_root, deleted_at, tracked_folders_json);
CREATE TABLE orchestration_v2_projection_threads (thread_id, project_id, archived_at, deleted_at, payload_json);
CREATE TABLE orchestration_v2_projection_runs (thread_id, status, provider);
SQL

# A repository T3 tracks inside a folder project, with an origin to push to.
g init -q --bare "$WORK/origin.git"
repo="$HOME/proj/repo"
g clone -q "$WORK/origin.git" "$repo" 2>/dev/null
g -C "$repo" commit -q --allow-empty -m base && g -C "$repo" push -q origin main
sqlite3 "$db" "INSERT INTO projection_projects VALUES ('p', '$HOME/proj', NULL, json_array(json_object('path', '$repo')));"

old=$(( $(date +%s) - 5 * 86400 ))
idle_since() { # worktree path, epoch: the sweep reads last use from the index and HEAD log
  local gitdir; gitdir="$(g -C "$1" rev-parse --absolute-git-dir)"
  touch -t "$(date -r "$2" +%Y%m%d%H%M.%S)" "$gitdir/index" "$gitdir/logs/HEAD"
}
add_wt() { # name, idle-since (epoch), path (default $WORK/wt-name), repository (default $repo)
  local path="${3:-$WORK/wt-$1}"
  g -C "${4:-$repo}" worktree add -q -b "b-$1" "$path"
  idle_since "$path" "$2"
}
thread() { # id, worktree path, settled (1/0), deleted (1/0)
  sqlite3 "$db" "INSERT INTO orchestration_v2_projection_threads VALUES ('$1', 'p', NULL, $([ "$4" = 1 ] && echo "'x'" || echo NULL), json_object('worktreePath', '$2', 'settledAt', $([ "$3" = 1 ] && echo "'2000-01-01'" || echo NULL)));"
}

# Orphan with uncommitted, untracked and unpushed work: archived, then removed.
add_wt orphan "$old"
echo tracked > "$WORK/wt-orphan/kept.txt"; g -C "$WORK/wt-orphan" add kept.txt; g -C "$WORK/wt-orphan" commit -qm unpushed
echo dirty >> "$WORK/wt-orphan/kept.txt"; echo new > "$WORK/wt-orphan/untracked.txt"
idle_since "$WORK/wt-orphan" "$old"
# Recently used orphan: kept.
add_wt recent "$(date +%s)"
# A thread's own worktree, settled: T3's to remove, kept.
add_wt owned "$old"; thread owned "$WORK/wt-owned" 1 0
# Its thread was deleted: an orphan again.
add_wt deleted "$old"; thread deleted "$WORK/wt-deleted" 1 1
# Inside an active thread's scratch folder: kept. Inside a settled one's: removed.
add_wt scratch-live "$old" "$WORK/scratch-live/wt"; thread live "$WORK/scratch-live" 0 0
add_wt scratch-done "$old" "$WORK/scratch-done/wt"; thread done "$WORK/scratch-done" 1 0
# T3's folder for a settled thread spanning several repos, with this repo checked out inside:
# T3 removes that folder itself, so kept.
add_wt mirror "$old" "$HOME/.t3/worktrees/proj/t3-mirror/repo"; thread mirror "$HOME/.t3/worktrees/proj/t3-mirror" 1 0
# Locked for another reason: kept.
# Locked by an older T3 build, whose thread has since settled: the lock is released, and
# the worktree is left for T3 to remove, since its thread owns it.
add_wt locked "$old"; g -C "$repo" worktree lock --reason "on a USB disk" "$WORK/wt-locked"
add_wt legacy "$old"; g -C "$repo" worktree lock --reason "Unsettled T3 thread legacy" "$WORK/wt-legacy"; thread legacy "$WORK/wt-legacy" 1 0
# Behind an open PR: kept.
add_wt pr "$old"
# A process working in it: kept.
add_wt busy "$old"; (cd "$WORK/wt-busy" && exec sleep 300) & sleeper=$!
# A tool's cached checkout: kept.
add_wt cache "$old" "$HOME/.cache/tool/checkout"
# A registered worktree whose folder is gone: pruned.
add_wt gone "$old"; rm -rf "$WORK/wt-gone"
# A worktree inside another: both archived, the inner one first, so neither loses files.
add_wt outer "$old"; add_wt inner "$old" "$WORK/wt-outer/inner"
echo inner-work > "$WORK/wt-outer/inner/file.txt"
# An idle worktree holding a kept (locked) one inside it: both kept, as removing it would delete the inner one.
add_wt shell "$old"; add_wt held "$old" "$WORK/wt-shell/held"; g -C "$repo" worktree lock "$WORK/wt-shell/held"
# Same folder name, same day, same commit: two archives, neither overwritten.
add_wt twin-a "$old" "$WORK/a/twin"; add_wt twin-b "$old" "$WORK/b/twin"
echo from-a > "$WORK/a/twin/which"; echo from-b > "$WORK/b/twin/which"
# A second project's repository with no remote at all: no PRs to ask about, so its orphan goes.
local_repo="$HOME/local"
g init -q "$local_repo" && g -C "$local_repo" commit -q --allow-empty -m base
sqlite3 "$db" "INSERT INTO projection_projects VALUES ('q', '$local_repo', NULL, NULL);"
add_wt local "$old" "" "$local_repo"

printf '#!/bin/bash\necho %s\n' "'[{\"headRefName\":\"b-pr\",\"headRefOid\":\"0\"}]'" > "$WORK/bin/gh"; chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH"
sweep() { (cd / && /usr/bin/python3 "$BIN" "$@") >"$WORK/out" 2>&1; }

# Dry run touches nothing.
sweep || fail "dry run failed: $(cat "$WORK/out")"
grep -qF "Would archive and remove $WORK/wt-orphan" "$WORK/out" || fail "dry run didn't list the orphan: $(cat "$WORK/out")"
[ -d "$WORK/wt-orphan" ] || fail "dry run removed a worktree"
grep -q 'Unsettled T3 thread' "$(g -C "$WORK/wt-legacy" rev-parse --absolute-git-dir)/locked" || fail "dry run unlocked"

sweep --execute || fail "sweep failed: $(cat "$WORK/out")"
for n in orphan deleted outer local; do [ ! -e "$WORK/wt-$n" ] || fail "$n not removed: $(cat "$WORK/out")"; done
inner_ref="$(g -C "$repo" for-each-ref --format='%(refname)' 'refs/archive/worktrees/inner*')"
[ "$(g -C "$repo" show "$inner_ref:file.txt" 2>/dev/null)" = inner-work ] || fail "inner worktree's work lost: $(cat "$WORK/out")"
[ ! -e "$WORK/scratch-done/wt" ] || fail "worktree in a settled thread's scratch not removed"
[ ! -e "$WORK/a/twin" ] && [ ! -e "$WORK/b/twin" ] || fail "twins not removed: $(cat "$WORK/out")"
[ "$(for r in $(g -C "$repo" for-each-ref --format='%(refname)' 'refs/archive/worktrees/twin-*'); do g -C "$repo" show "$r:which"; done | sort | tr '\n' ' ')" = "from-a from-b " ] ||
  fail "an archive overwrote another: $(g -C "$repo" for-each-ref refs/archive)"
for p in "$HOME/.t3/worktrees/proj/t3-mirror/repo" "$WORK/wt-shell" "$WORK/wt-shell/held" "$WORK/wt-recent" "$WORK/wt-owned" "$WORK/scratch-live/wt" "$WORK/wt-locked" "$WORK/wt-legacy" "$WORK/wt-pr" "$WORK/wt-busy" "$HOME/.cache/tool/checkout"; do
  [ -d "$p" ] || fail "removed $p: $(cat "$WORK/out")"
done
[ ! -e "$(g -C "$WORK/wt-legacy" rev-parse --absolute-git-dir)/locked" ] || fail "legacy lock not released"
g -C "$repo" worktree list --porcelain | grep -qF "$WORK/wt-gone" && fail "missing worktree not pruned"

# The archive holds the unpushed commit plus uncommitted and untracked work.
ref="$(g -C "$repo" for-each-ref --format='%(refname)' 'refs/archive/worktrees/wt-orphan*')"
[ -n "$ref" ] || fail "no archive ref: $(g -C "$repo" for-each-ref refs/archive)"
[ "$(g -C "$repo" show "$ref:kept.txt")" = "$(printf 'tracked\ndirty')" ] || fail "archive lost uncommitted work"
[ "$(g -C "$repo" show "$ref:untracked.txt")" = new ] || fail "archive lost untracked work"
g -C "$repo" log --format=%s "$ref" | grep -qx unpushed || fail "archive lost the unpushed commit"
tail -1 "$WORK/out" | grep -qE '^Archived and removed 8 worktree' || fail "no summary last line: $(tail -1 "$WORK/out")"

# Can't list open PRs: nothing in that repository is removed.
add_wt nogh "$old"
printf '#!/bin/bash\nexit 1\n' > "$WORK/bin/gh"
sweep --execute || fail "sweep failed without gh: $(cat "$WORK/out")"
[ -d "$WORK/wt-nogh" ] || fail "removed a worktree without knowing its PRs"
grep -qF "could not list open pull requests" "$WORK/out" || fail "gh failure not reported: $(cat "$WORK/out")"

# No gh on PATH at all (a timer's bare environment): that repository is skipped too, without crashing.
mkdir "$WORK/nogh"; for tool in git lsof; do ln -s "$(command -v "$tool" || echo "/usr/sbin/$tool")" "$WORK/nogh/$tool"; done
(cd / && PATH="$WORK/nogh" /usr/bin/python3 "$BIN" --execute) >"$WORK/out" 2>&1 || fail "sweep crashed without gh: $(cat "$WORK/out")"
[ -d "$WORK/wt-nogh" ] || fail "removed a worktree without gh"
grep -qF "could not list open pull requests" "$WORK/out" || fail "missing gh not reported: $(cat "$WORK/out")"

echo "ok worktree-sweep"
