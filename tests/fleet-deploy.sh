#!/bin/bash
# mise run fleet-deploy (real mise, this repo's mise.toml): it applies main here, fails when this
# host didn't apply the commit, then waits until `coord status --fleet` shows no drift, and fails
# when the hosts still differ at the deadline. It skips the wait under a coord with no fleet
# report (a rollback). dotfiles-apply, chezmoi, mise, coord and sleep are stubs; git is real.
#
#   ./tests/fleet-deploy.sh
# shellcheck disable=SC2015,SC2016 # stubs are single-quoted scripts; fail exits
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; echo "--- output"; cat "$WORK/out"; echo "--- log"; cat "$WORK/log"; exit 1; }

MISE="$(command -v mise)" || { echo "FAIL: mise isn't installed"; exit 1; }
command -v jq >/dev/null || { echo "FAIL: jq isn't installed"; exit 1; }
BIN="$WORK/home/.local/bin"
mkdir -p "$BIN"
ln -s "$("$MISE" which jq 2>/dev/null || command -v jq)" "$BIN/jq" # a real jq: under the fake HOME the mise shim for jq runs the stub mise
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
# dotfiles-apply records $APPLIED (default: the commit) unless APPLY_BROKEN.
stub dotfiles-apply 'echo "dotfiles-apply $*" >> "$LOG"; [ -z "${APPLY_BROKEN:-}" ] || exit 1
    mkdir -p "$HOME/.local/state/dotfiles-apply"; echo "${APPLIED:-$SHA}" > "$HOME/.local/state/dotfiles-apply/applied"'
stub chezmoi 'echo "b "'
stub mise 'case "$1" in x) shift 2; exec "$@" ;; esac'
stub sleep 'echo "sleep $*" >> "$LOG"'
# coord status reports drift for the first $DRIFT_POLLS polls.
stub coord 'case "$*" in
    "fleet report --help") [[ -n "${V2:-}" ]] ;;
    "status --fleet --json") n=$(grep -c "^poll" "$LOG"); echo poll >> "$LOG"
        if [ "$n" -lt "${DRIFT_POLLS:-0}" ]; then echo "{\"fleet\":{\"drift\":[{\"component\":\"skills\",\"values\":{\"a\":\"1111\",\"b\":\"9999\"}}]}}"
        else echo "{\"fleet\":{\"drift\":[]}}"; fi ;;
    "status --fleet") echo "coord status --fleet" >> "$LOG" ;;
esac'

src="$WORK/home/.local/share/chezmoi"
git init -q "$src"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
OLD="$(git -C "$src" rev-parse HEAD)"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
SHA="$(git -C "$src" rev-parse HEAD)"

# deploy [env...]: the task for $SHA. Exit status in $status.
deploy() {
    status=0
    : > "$WORK/log"
    (cd "$HERE" && env "$@" HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" LOG="$WORK/log" SHA="$SHA" \
        MISE_TRUSTED_CONFIG_PATHS="$HERE" MISE_TASK_RUN_AUTO_INSTALL=false MISE_YES=1 \
        "$MISE" run -q fleet-deploy "$SHA" --timeout "${TIMEOUT:-20}" </dev/null >"$WORK/out" 2>&1) || status=$?
}

deploy V2=1 DRIFT_POLLS=2
[[ $status -eq 0 ]] && grep -qx "dotfiles-apply --wait" "$WORK/log" && [[ "$(grep -c '^poll' "$WORK/log")" -eq 3 ]] &&
    grep -qx "coord status --fleet" "$WORK/log" && grep -q "skills: a=1111 b=9999" "$WORK/out" ||
    fail "didn't apply here, then wait, showing the drift, until the fleet agreed"
grep -q "no store on b" "$WORK/out" || fail "a host without a store wasn't named as unchecked"

deploy V2=1 APPLIED="$OLD"
[[ $status -ne 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a host that didn't apply the commit wasn't a failure"

deploy V2=1 APPLY_BROKEN=1
[[ $status -ne 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a failed apply here wasn't a failure"

TIMEOUT=0 deploy V2=1 DRIFT_POLLS=99
[[ $status -ne 0 ]] && grep -q "still differ" "$WORK/out" || fail "hosts that still differ at the deadline weren't a failure"

deploy DRIFT_POLLS=99
[[ $status -eq 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a coord with no fleet report wasn't skipped"
echo "PASS: fleet-deploy applies here, waits for the fleet to agree, and fails on a host that didn't apply or still differs"
