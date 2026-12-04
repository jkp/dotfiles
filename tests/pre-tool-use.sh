#!/bin/bash
# Tests for dot_claude/hooks/pre_tool_use.py:
#   - target-repo resolution via `git -C`, `cd`, `pushd`/`popd`, subshells, and compound commands
#   - `.claude-allow-main-push` opt-out and current-branch check scoped to the target repo
#   - fail-safe handling for unresolved variables / nonexistent paths
#   - preservation of existing guards (--no-verify, .claude-allow-main-push, .env, .git/hooks)
#
#   ./tests/pre-tool-use.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$HERE/dot_claude/hooks/pre_tool_use.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*"; exit 1; }
command -v python3 >/dev/null || { echo "SKIP: needs python3"; exit 0; }
command -v git >/dev/null || { echo "SKIP: needs git"; exit 0; }

# Isolate test git repos from outer git hooks (e.g. GIT_DIR/GIT_INDEX_FILE set during pre-commit).
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

init_repo() {
    local dir="$1" branch="${2:-main}"
    mkdir -p "$dir"
    git -C "$dir" -c core.hooksPath=/dev/null init -q -b "$branch"
    git -C "$dir" config core.hooksPath /dev/null
    git -C "$dir" config user.email "test@example.com"
    git -C "$dir" config user.name "Test User"
    git -C "$dir" commit --allow-empty -q -m "init"
}

# Build real temporary git repositories with distinct branches and opt-out states.
ALLOWED="$WORK/allowed-repo"
PROTECTED="$WORK/protected-repo"
PROTECTED_FEAT="$WORK/protected-feat-repo"
SPACED="$WORK/allowed repo with spaces"
PARENT="$WORK/parent"
ALLOWED_SUB="$PARENT/allowed-sub"
PROTECTED_SUB="$PARENT/protected-sub"

init_repo "$ALLOWED" main
touch "$ALLOWED/.claude-allow-main-push"
mkdir -p "$ALLOWED/nested/dir"

init_repo "$PROTECTED" main
init_repo "$PROTECTED_FEAT" feat/x

init_repo "$SPACED" main
touch "$SPACED/.claude-allow-main-push"

init_repo "$ALLOWED_SUB" main
touch "$ALLOWED_SUB/.claude-allow-main-push"

init_repo "$PROTECTED_SUB" main

# Run the hook from $1 (cwd) with tool_name=$2 and JSON tool_input constructed by python3.
run_hook() {
    local cwd="$1" tool="$2" key="$3" val="$4"
    local rc=0
    local out
    out="$(
        cd "$cwd"
        python3 -c 'import json, sys; print(json.dumps({"tool_name": sys.argv[1], "tool_input": {sys.argv[2]: sys.argv[3]}}))' \
            "$tool" "$key" "$val" \
        | python3 "$HOOK" 2>&1
    )" || rc=$?
    LAST_OUT="$out"
    return "$rc"
}

expect_allow() {
    local desc="$1" cwd="$2" cmd="$3"
    local rc=0
    run_hook "$cwd" Bash command "$cmd" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "$desc: expected allow (exit 0), got exit $rc: $LAST_OUT"
}

expect_block() {
    local desc="$1" cwd="$2" cmd="$3"
    local rc=0
    run_hook "$cwd" Bash command "$cmd" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "$desc: expected block (exit 2), got exit $rc: $LAST_OUT"
}

expect_tool_block() {
    local desc="$1" cwd="$2" tool="$3" key="$4" val="$5"
    local rc=0
    run_hook "$cwd" "$tool" "$key" "$val" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "$desc: expected block (exit 2), got exit $rc: $LAST_OUT"
}

expect_tool_allow() {
    local desc="$1" cwd="$2" tool="$3" key="$4" val="$5"
    local rc=0
    run_hook "$cwd" "$tool" "$key" "$val" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "$desc: expected allow (exit 0), got exit $rc: $LAST_OUT"
}

# --- 1. Cross-repo git -C targeting ---
expect_allow "git -C allowed from protected cwd" \
    "$PROTECTED" "git -C '$ALLOWED' push origin main"

expect_block "git -C protected from allowed cwd" \
    "$ALLOWED" "git -C '$PROTECTED' push origin main"

expect_allow "attached git -C<allowed> from protected cwd" \
    "$PROTECTED" "git -C'$ALLOWED' push origin main"

expect_allow "multiple -C flags to allowed subrepo" \
    "$PROTECTED" "git -C '$PARENT' -C allowed-sub push origin main"

expect_block "multiple -C flags to protected subrepo from allowed cwd" \
    "$ALLOWED" "git -C '$PARENT' -C protected-sub push origin main"

# --- 2. cd / pushd / popd / subshells / spaces / tilde ---
expect_allow "cd allowed && git push main from protected cwd" \
    "$PROTECTED" "cd '$ALLOWED' && git push origin main"

expect_allow "cd allowed subdir && git push main from protected cwd" \
    "$PROTECTED" "cd '$ALLOWED/nested/dir' && git push origin main"

expect_allow "cd quoted path with spaces && git push main" \
    "$PROTECTED" "cd \"$SPACED\" && git push origin main"

expect_block "cd protected && git push main from allowed cwd" \
    "$ALLOWED" "cd '$PROTECTED' && git push origin main"

expect_block "cd protected; git push main from allowed cwd" \
    "$ALLOWED" "cd '$PROTECTED'; git push origin main"

expect_allow "newline-separated cd allowed + git push main" \
    "$PROTECTED" $'cd '"'$ALLOWED'"$'\ngit push origin main'

expect_block "newline-separated cd protected + git push main from allowed cwd" \
    "$ALLOWED" $'cd '"'$PROTECTED'"$'\ngit push origin main'

expect_block "subshell cd allowed does not leak to outer protected push" \
    "$PROTECTED" "( cd '$ALLOWED' && git push origin main ) && git push origin main"

expect_block "subshell cd protected from allowed cwd is blocked" \
    "$ALLOWED" "( cd '$PROTECTED' && git push origin main )"

expect_block "pushd allowed then popd back to protected blocks second push" \
    "$PROTECTED" "pushd '$ALLOWED' && git push origin main && popd && git push origin main"

# Tilde expansion against HOME
rc=0
out="$(
    cd "$PROTECTED"
    HOME="$WORK" python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "git -C ~/allowed-repo push origin main"}}))' \
    | HOME="$WORK" python3 "$HOOK" 2>&1
)" || rc=$?
[[ "$rc" -eq 0 ]] || fail "tilde expansion git -C ~/allowed-repo: expected allow (exit 0), got $rc: $out"

# --- 3. Bare push & HEAD checks target repo branch, not hook cwd branch ---
expect_block "bare push to protected repo on main (while cwd is on feat/x)" \
    "$PROTECTED_FEAT" "git -C '$PROTECTED' push"

expect_allow "bare push to protected repo on feat/x (while cwd is on main)" \
    "$PROTECTED" "git -C '$PROTECTED_FEAT' push"

expect_block "cd protected(main) && bare push (while cwd is on feat/x)" \
    "$PROTECTED_FEAT" "cd '$PROTECTED' && git push"

expect_allow "cd protected(feat/x) && bare push (while cwd is on main)" \
    "$PROTECTED" "cd '$PROTECTED_FEAT' && git push"

expect_block "git -C protected(main) push origin HEAD (while cwd is on feat/x)" \
    "$PROTECTED_FEAT" "git -C '$PROTECTED' push origin HEAD"

expect_allow "git -C protected(feat/x) push origin HEAD (while cwd is on main)" \
    "$PROTECTED" "git -C '$PROTECTED_FEAT' push origin HEAD"

# --- 4. Compound commands & refspecs ---
expect_block "compound command: allowed push then protected push" \
    "$PROTECTED" "cd '$ALLOWED' && git push origin main && cd '$PROTECTED' && git push origin main"

expect_block "refspec HEAD:main on feat/x repo" \
    "$PROTECTED_FEAT" "git push origin HEAD:main"

expect_block "refspec feat:main on feat/x repo" \
    "$PROTECTED_FEAT" "git push origin feat/x:main"

expect_block "refspec refs/heads/main on feat/x repo" \
    "$PROTECTED_FEAT" "git push origin refs/heads/main"

expect_block "refspec HEAD:refs/heads/master on feat/x repo" \
    "$PROTECTED_FEAT" "git push origin HEAD:refs/heads/master"

expect_block "refspec :main (delete remote main) on feat/x repo" \
    "$PROTECTED_FEAT" "git push origin :main"

expect_allow "explicit feature branch push from main" \
    "$PROTECTED" "git push origin feat/x"

expect_allow "explicit HEAD:feat/x push from main" \
    "$PROTECTED" "git push origin HEAD:feat/x"

expect_allow "git commit mentioning git push main is not falsely blocked" \
    "$PROTECTED" 'git commit -m "fix git push origin main guard"'

expect_block "redirection attached without space does not bypass main check" \
    "$PROTECTED_FEAT" "git push origin main>/dev/null 2>&1"

expect_block "bare push with stderr redirection on protected main repo" \
    "$PROTECTED" "git push 2>&1"

# --- 5. Fail-safe on unresolved variable / nonexistent path ---
expect_block "unresolved variable cd \$DIR && git push main from allowed cwd" \
    "$ALLOWED" 'cd "$DIR" && git push origin main'

expect_block "unresolved variable git -C \$DIR push main from allowed cwd" \
    "$ALLOWED" 'git -C "$DIR" push origin main'

expect_block "unresolved variable cd \$DIR && bare git push from allowed cwd" \
    "$ALLOWED" 'cd "$DIR" && git push'

expect_allow "unresolved variable cd \$DIR && explicit feature push" \
    "$ALLOWED" 'cd "$DIR" && git push origin feat/safe'

expect_block "nonexistent dir git -C /nonexistent push main from allowed cwd" \
    "$ALLOWED" "git -C '$WORK/does-not-exist' push origin main"

# --- 6. Existing guards preserved ---
expect_block "--no-verify blocked" \
    "$ALLOWED" "git commit --no-verify -m 'bypass'"

expect_block ".claude-allow-main-push touch via Bash blocked" \
    "$PROTECTED" "touch .claude-allow-main-push"

expect_tool_block ".claude-allow-main-push Write blocked" \
    "$PROTECTED" Write file_path "$PROTECTED/.claude-allow-main-push"

expect_block ".env read via Bash blocked" \
    "$ALLOWED" "cat .env"

expect_tool_block ".env Read blocked" \
    "$ALLOWED" Read file_path "$ALLOWED/.env"

expect_tool_allow ".env.sample Read allowed" \
    "$ALLOWED" Read file_path "$ALLOWED/.env.sample"

expect_block ".git/hooks manipulation blocked" \
    "$ALLOWED" "rm -f .git/hooks/pre-commit"

echo "PASS: pre_tool_use.py push-guard cwd resolution and existing guards"
