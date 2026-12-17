#!/bin/bash
# mise run fleet-deploy (real mise, this repo's mise.toml): it applies the commit on every coord host,
# this one locally and the rest over ssh, stops at a host that fails, fails when a host without a store
# differs from one with a store, and skips the checks under a coord with no fleet report (a rollback).
# chezmoi, git, ssh, mise and coord are stubs.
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
stub() { printf '#!/bin/bash\nhost="${FAKEHOST:-$LOCAL}"\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
stub chezmoi 'case "$*" in
    *.chezmoi.hostname*) echo "$LOCAL" ;;
    *.coord.hosts*) echo "$HOSTS" ;;
    apply*) echo "$host chezmoi $*" >> "$LOG"; [[ "$host" != "${APPLY_BROKEN:-}" ]] ;;
esac'
stub git 'echo "$host git $*" >> "$LOG"; [[ "$1 $2 $3" != "-C $HOME/.local/share/chezmoi fetch" || "$host" != "${BROKEN:-}" ]]'
stub ssh 'h="$1"; shift; FAKEHOST="$h" exec "$@"'
stub mise 'case "$1" in install) echo "$host mise $*" >> "$LOG" ;; x) shift 2; exec "$@" ;; esac'
stub coord 'case "$*" in
    "fleet report --help") [[ -n "${V2:-}" ]] ;;
    "fleet report --json") cat "$REPORTS/$host.json" ;;
    "status --fleet") echo "$host coord status --fleet" >> "$LOG" ;;
esac'
mkdir -p "$WORK/reports"
report() { # report <host> <stored> <component=version...>
    local host="$1" stored="$2"; shift 2
    printf '%s\n' "$@" | jq -Rn --arg h "$host" --argjson s "$stored" \
        '{schema: "coord.fleet.report/1", host: $h, stored: $s, components: [inputs | split("=") | {component: .[0], version: .[1], digest: null}]}' \
        > "$WORK/reports/$host.json"
}

# deploy [env...]: the task for commit abc123 on hosts a (this one), b and c. Exit status in $status.
deploy() {
    status=0
    : > "$WORK/log"
    (cd "$HERE" && env "$@" HOME="$WORK/home" LOG="$WORK/log" REPORTS="$WORK/reports" LOCAL=a HOSTS="a b c" \
        MISE_TRUSTED_CONFIG_PATHS="$HERE" MISE_TASK_RUN_AUTO_INSTALL=false MISE_YES=1 \
        "$MISE" run -q fleet-deploy abc123 </dev/null >"$WORK/out" 2>&1) || status=$?
}

report a true coord=0.4.0 skills=1111 hooks.antigravity=2222
report b true coord=0.4.0 skills=1111
report c false coord=0.4.0 skills=1111 t3=0.0.9
deploy V2=1
[[ $status -eq 0 ]] || fail "a fleet that agrees didn't deploy"
for h in a b c; do
    grep -q "^$h git -C $WORK/home/.local/share/chezmoi worktree add -q --detach .* abc123$" "$WORK/log" &&
        grep -q "^$h chezmoi apply --source " "$WORK/log" && grep -q "^$h mise install" "$WORK/log" ||
        fail "host $h didn't get a detached-worktree apply of the commit and a mise install"
done
grep -qx "a coord status --fleet" "$WORK/log" || fail "the fleet wasn't checked with coord status --fleet"

report c false coord=0.4.0 skills=9999
deploy V2=1
[[ $status -ne 0 ]] && grep -q "c skills 9999" "$WORK/out" || fail "a host without a store that differs didn't fail the deploy"
! grep -q "status --fleet" "$WORK/log" || fail "the deploy went on after a host differed"

deploy
[[ $status -eq 0 ]] && ! grep -q "status --fleet" "$WORK/log" || fail "a coord with no fleet report wasn't skipped"

deploy V2=1 BROKEN=b
[[ $status -ne 0 ]] && ! grep -q "^c " "$WORK/log" || fail "the deploy didn't stop at a host that failed"

# A failed chezmoi apply still cleans up its detached worktree via trap.
deploy V2=1 APPLY_BROKEN=b
[[ $status -ne 0 ]] && grep -q "^b git -C $WORK/home/.local/share/chezmoi worktree remove --force " "$WORK/log" &&
    ! grep -q "^c " "$WORK/log" || fail "a failed chezmoi apply didn't clean up its worktree"

# If no host reports stored: true, the jq comparison skips cleanly instead of crashing on null.
report a false coord=0.4.0 skills=1111
report b false coord=0.4.0 skills=1111
report c false coord=0.4.0 skills=1111
deploy V2=1
[[ $status -eq 0 ]] || fail "all-unstored reports caused jq to fail"
echo "PASS: fleet-deploy applies on every host, stops at a failure, cleans up on apply error, and compares unstored hosts safely"
