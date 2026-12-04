#!/bin/bash
# Tests for dot_claude/hooks/pre_tool_use.py:
#   - target-repo resolution via `git -C`, `--git-dir`/`--work-tree`, `cd`, `pushd`/`popd`, subshells
#   - `.claude-allow-main-push` same-repo verification and target-repo branch/config checks
#   - inherited/inline OLDPWD and fail-closed handling for conditional `cd` and unresolved paths
#   - strict refspec checking (matching `:`, wildcards, `--all`, `--mirror`, `--delete`, `push.default`)
#   - fail-closed exit 2 on push-inspection exceptions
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

# Build real temporary git repositories with distinct branches, configs, and opt-out states.
ALLOWED="$WORK/allowed-repo"
PROTECTED="$WORK/protected-repo"
PROTECTED_FEAT="$WORK/protected-feat-repo"
MATCHING_FEAT="$WORK/matching-feat-repo"
REFSPEC_FEAT="$WORK/refspec-feat-repo"
TRACK_MAIN_FEAT="$WORK/track-main-feat-repo"
MIRROR_FEAT="$WORK/mirror-feat-repo"
SPACED="$WORK/allowed repo with spaces"
PARENT="$WORK/parent"
ALLOWED_SUB="$PARENT/allowed-sub"
PROTECTED_SUB="$PARENT/protected-sub"
NON_REPO="$WORK/outside-any-repo"

mkdir -p "$NON_REPO"

init_repo "$ALLOWED" main
touch "$ALLOWED/.claude-allow-main-push"
mkdir -p "$ALLOWED/nested/dir"

init_repo "$PROTECTED" main
init_repo "$PROTECTED_FEAT" feat/x

init_repo "$MATCHING_FEAT" feat/x
git -C "$MATCHING_FEAT" config push.default matching

init_repo "$REFSPEC_FEAT" feat/x
git -C "$REFSPEC_FEAT" config remote.origin.push '+refs/heads/*:refs/heads/*'

init_repo "$TRACK_MAIN_FEAT" feat/x
git -C "$TRACK_MAIN_FEAT" config push.default upstream
git -C "$TRACK_MAIN_FEAT" config branch.feat/x.remote origin
git -C "$TRACK_MAIN_FEAT" config branch.feat/x.merge refs/heads/main

init_repo "$MIRROR_FEAT" feat/x
git -C "$MIRROR_FEAT" config remote.origin.mirror true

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

# --- 1. Cross-repo git -C and --git-dir / --work-tree targeting ---
expect_allow "git -C allowed from protected cwd" \
    "$PROTECTED" "git -C '$ALLOWED' push origin main"

expect_block "git -C protected from allowed cwd" \
    "$ALLOWED" "git -C '$PROTECTED' push origin main"

expect_allow "multiple -C flags to allowed subrepo" \
    "$PROTECTED" "git -C '$PARENT' -C allowed-sub push origin main"

expect_block "multiple -C flags to protected subrepo from allowed cwd" \
    "$ALLOWED" "git -C '$PARENT' -C protected-sub push origin main"

expect_allow "git --git-dir=<allowed>/.git from outside any git repo" \
    "$NON_REPO" "git --git-dir='$ALLOWED/.git' push origin main"

expect_block "git --git-dir=<protected>/.git from inside allowed repo" \
    "$ALLOWED" "git --git-dir='$PROTECTED/.git' push origin main"

expect_block "git --git-dir=<protected>/.git --work-tree=<allowed> rejects unrelated marker" \
    "$NON_REPO" "git --git-dir='$PROTECTED/.git' --work-tree='$ALLOWED' push origin main"

expect_block "relative --git-dir=.git resolves after -C <protected> (git option order)" \
    "$ALLOWED" "git --git-dir=.git -C '$PROTECTED' push origin main"

expect_allow "relative --git-dir=.git resolves after -C <allowed> (git option order)" \
    "$PROTECTED" "git --git-dir=.git -C '$ALLOWED' push origin main"

# --- 2. cd / pushd / popd / subshells / spaces / tilde / OLDPWD / conditional cd ---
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

# Inherited OLDPWD via process env
rc=0
out="$(
    cd "$PROTECTED"
    python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "cd - && git push origin main"}}))' \
    | OLDPWD="$ALLOWED" python3 "$HOOK" 2>&1
)" || rc=$?
[[ "$rc" -eq 0 ]] || fail "inherited OLDPWD=<allowed> cd - && git push origin main: expected allow (exit 0), got $rc: $out"

# Inline OLDPWD assignment on cd -
expect_allow "inline OLDPWD=<allowed> cd - && git push origin main" \
    "$PROTECTED" "OLDPWD='$ALLOWED' cd - && git push origin main"

# Unset OLDPWD fails closed
rc=0
out="$(
    cd "$ALLOWED"
    python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "cd - && git push origin main"}}))' \
    | env -u OLDPWD python3 "$HOOK" 2>&1
)" || rc=$?
[[ "$rc" -eq 2 ]] || fail "unset OLDPWD cd - && git push origin main: expected block (exit 2), got $rc: $out"

# Conditional / failed cd must not be trusted across uncertain control flow
expect_block "conditional cd <allowed> || true; git push main from protected cwd" \
    "$PROTECTED" "cd '$ALLOWED' || true; git push origin main"

expect_block "conditional false && cd <allowed>; git push main from protected cwd" \
    "$PROTECTED" "false && cd '$ALLOWED'; git push origin main"

expect_block "failed cd <nonexistent> || git push main from allowed cwd" \
    "$ALLOWED" "cd '$WORK/does-not-exist' || git push origin main"

# Tilde expansion against HOME
rc=0
out="$(
    cd "$PROTECTED"
    HOME="$WORK" python3 -c 'import json; print(json.dumps({"tool_name": "Bash", "tool_input": {"command": "git -C ~/allowed-repo push origin main"}}))' \
    | HOME="$WORK" python3 "$HOOK" 2>&1
)" || rc=$?
[[ "$rc" -eq 0 ]] || fail "tilde expansion git -C ~/allowed-repo: expected allow (exit 0), got $rc: $out"

# --- 3. Bare push & HEAD checks target repo branch and git push config ---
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

expect_block "bare push blocked when push.default=matching even on feat/x" \
    "$MATCHING_FEAT" "git push"

expect_block "bare push blocked when remote.origin.push has wildcard even on feat/x" \
    "$REFSPEC_FEAT" "git push"

expect_block "bare push blocked when feat/x tracks refs/heads/main under push.default=upstream" \
    "$TRACK_MAIN_FEAT" "git push"

expect_block "bare push blocked when remote.origin.mirror=true on feat/x" \
    "$MIRROR_FEAT" "git push"

expect_block "git push origin blocked when remote.origin.mirror=true on feat/x" \
    "$MIRROR_FEAT" "git push origin"

# --- 3b. Inline git config overrides & alias overrides ---
expect_block "git -c push.default=matching push blocked on feat/x" \
    "$PROTECTED_FEAT" "git -c push.default=matching push"

expect_block "git -c remote.origin.push=refs/heads/main:refs/heads/main push blocked on feat/x" \
    "$PROTECTED_FEAT" "git -c remote.origin.push=refs/heads/main:refs/heads/main push"

expect_block "GIT_CONFIG_COUNT=1 git push blocked on feat/x" \
    "$PROTECTED_FEAT" "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=push.default GIT_CONFIG_VALUE_0=matching git push"

expect_block "git -c alias.p=push p origin main blocked on protected repo" \
    "$PROTECTED" "git -c alias.p=push p origin main"

expect_allow "git -c alias.p=push -C <allowed> p origin main allowed" \
    "$PROTECTED" "git -c alias.p=push -C '$ALLOWED' p origin main"

expect_allow "benign git -c user.name=Test push origin feat/x allowed on main" \
    "$PROTECTED" "git -c user.name=Test push origin feat/x"

# --- 3c. Wrapped commands, eval, and command substitutions ---
expect_block "timeout 30 git push origin main blocked" \
    "$PROTECTED" "timeout 30 git push origin main"

expect_block "gtimeout 30 git -C <protected> push origin main blocked from allowed cwd" \
    "$ALLOWED" "gtimeout 30 git -C '$PROTECTED' push origin main"

expect_allow "timeout 30 git -C <allowed> push origin main allowed from protected cwd" \
    "$PROTECTED" "timeout 30 git -C '$ALLOWED' push origin main"

expect_block "sudo git push origin main blocked" \
    "$PROTECTED" "sudo git push origin main"

expect_block "nice -n 10 git push origin main blocked" \
    "$PROTECTED" "nice -n 10 git push origin main"

expect_block "mise exec -- git push origin main blocked" \
    "$PROTECTED" "mise exec -- git push origin main"

expect_block "echo main | xargs git push origin blocked even on feat/x" \
    "$PROTECTED_FEAT" "echo main | xargs git push origin"

expect_block "eval git push origin main blocked" \
    "$PROTECTED" 'eval "git push origin main"'

expect_block "command substitution echo \$(git push origin main) blocked" \
    "$PROTECTED" 'echo $(git push origin main)'

expect_block "backtick substitution echo \`git push origin main\` blocked" \
    "$PROTECTED" 'echo `git push origin main`'

expect_block "assignment command substitution x=\$(git push origin main) blocked" \
    "$PROTECTED" 'x=$(git push origin main)'

expect_allow "command substitution in allowed repo allowed" \
    "$ALLOWED" 'echo $(git push origin main)'

# --- 3d. Adjacent quoted + unquoted pieces in one shell word ---
expect_block "adjacent quoted var + path git -C \"\$HOME\"/repo push origin main blocked from allowed cwd" \
    "$ALLOWED" 'git -C "$HOME"/repo push origin main'

expect_block "adjacent quoted prefix + path git -C \"$PARENT\"/../protected-repo push origin main blocked" \
    "$ALLOWED" "git -C \"$PARENT\"/../protected-repo push origin main"

expect_block "adjacent quoted + unquoted refspec git push origin \"ma\"in blocked" \
    "$PROTECTED_FEAT" 'git push origin "ma"in'

expect_block "adjacent single-quoted chunks git push origin 'ma''in' blocked" \
    "$PROTECTED_FEAT" "git push origin 'ma''in'"

expect_block "adjacent quoted cd \"$PARENT\"/../protected-repo && git push origin main blocked from allowed cwd" \
    "$ALLOWED" "cd \"$PARENT\"/../protected-repo && git push origin main"

# --- 4. Compound commands, strict refspecs, wildcards, matching, delete ---
expect_block "compound command: allowed push then protected push" \
    "$PROTECTED" "cd '$ALLOWED' && git push origin main && cd '$PROTECTED' && git push origin main"

expect_block "matching push refspec ':' blocked on feat/x" \
    "$PROTECTED_FEAT" "git push origin :"

expect_block "wildcard refspec 'refs/heads/*' blocked on feat/x" \
    "$PROTECTED_FEAT" "git push origin 'refs/heads/*'"

expect_block "git push --all blocked on feat/x" \
    "$PROTECTED_FEAT" "git push --all"

expect_block "git push --mirror blocked on feat/x" \
    "$PROTECTED_FEAT" "git push --mirror"

expect_block "git push --delete origin main blocked on feat/x" \
    "$PROTECTED_FEAT" "git push --delete origin main"

expect_allow "git push --delete origin feat/x allowed on main" \
    "$PROTECTED" "git push --delete origin feat/x"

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

expect_allow "git push -u origin feat/x allowed from main" \
    "$PROTECTED" "git push -u origin feat/x"

expect_allow "explicit HEAD:feat/x push from main" \
    "$PROTECTED" "git push origin HEAD:feat/x"

expect_allow "git commit mentioning git push main is not falsely blocked" \
    "$PROTECTED" 'git commit -m "fix git push origin main guard"'

expect_block "redirection attached without space does not bypass main check" \
    "$PROTECTED_FEAT" "git push origin main>/dev/null 2>&1"

expect_block "bare push with stderr redirection on protected main repo" \
    "$PROTECTED" "git push 2>&1"

# --- 5. Fail-safe on unresolved variable / command substitution / nonexistent path / errors ---
expect_block "unresolved variable cd \$DIR && git push main from allowed cwd" \
    "$ALLOWED" 'cd "$DIR" && git push origin main'

expect_block "unresolved variable git -C \$DIR push main from allowed cwd" \
    "$ALLOWED" 'git -C "$DIR" push origin main'

expect_block "unquoted command substitution git -C \$(pwd) push main from allowed cwd" \
    "$ALLOWED" 'git -C $(pwd) push origin main'

expect_block "bash -c with unresolved variable and push main from allowed cwd" \
    "$ALLOWED" 'bash -c "cd $DIR && git push origin main"'

expect_block "unresolved variable cd \$DIR && bare git push from allowed cwd" \
    "$ALLOWED" 'cd "$DIR" && git push'

expect_allow "unresolved variable cd \$DIR && explicit feature push" \
    "$ALLOWED" 'cd "$DIR" && git push origin feat/safe'

expect_block "nonexistent dir git -C /nonexistent push main from allowed cwd" \
    "$ALLOWED" "git -C '$WORK/does-not-exist' push origin main"

# Push-inspection exception must fail closed (exit 2 + BLOCKED diagnostic on stderr)
rc=0
err_out="$(
    python3 - "$HOOK" <<'PY' 2>&1
import importlib.util, io, json, sys
spec = importlib.util.spec_from_file_location("pre_tool_use", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
def boom(*_args, **_kwargs):
    raise RuntimeError("simulated parser crash")
mod.check_protected_push = boom
sys.stdin = io.StringIO(json.dumps({"tool_name": "Bash", "tool_input": {"command": "git push origin feat/x"}}))
mod.main()
PY
)" || rc=$?
[[ "$rc" -eq 2 ]] || fail "inspection error should fail closed (exit 2), got exit $rc: $err_out"
grep -q "BLOCKED:" <<<"$err_out" || fail "inspection error should print BLOCKED diagnostic to stderr: $err_out"

# Invalid JSON on stdin exits 0 gracefully
rc=0
bad_json_out="$(printf '{not-valid-json' | python3 "$HOOK" 2>&1)" || rc=$?
[[ "$rc" -eq 0 ]] || fail "invalid JSON on stdin should exit 0, got exit $rc: $bad_json_out"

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
