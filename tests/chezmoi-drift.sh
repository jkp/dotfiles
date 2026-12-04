#!/bin/bash
# An interactive fish start shows the previous drift summary at once and
# refreshes it in the background, so startup never waits on the scan.
#
#   ./tests/chezmoi-drift.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
command -v fish >/dev/null || { echo "SKIP: needs fish"; exit 0; }

# A slow stand-in for the real scan, autoloaded by the foreground/background fish.
mkdir -p "$WORK/config/fish/functions" "$WORK/cache"
printf 'function chezmoi-check; touch "%s/ran"; sleep 2; echo "fresh $argv"; end\n' "$WORK" \
    > "$WORK/config/fish/functions/chezmoi-check.fish"

DRIFT_SCRIPT="source '$HERE/dot_config/fish/conf.d/chezmoi-drift.fish'"

start_tty_shell() {
    # CI=true takes the foreground path; this tests the interactive-TTY path.
    # Capture fish output via a file so script(1) PTY echo (e.g. ^D on EOF) doesn't pollute it,
    # while stdin stays attached to the PTY.
    local out_file="$WORK/tty.out"
    : > "$out_file"
    local probe="$DRIFT_SCRIPT >'$out_file' 2>&1"
    local tty_cmd
    if [[ "$(uname)" == Darwin ]]; then
        tty_cmd=(script -q /dev/null fish --no-config -i -c "$probe")
    else
        tty_cmd=(script -qec "fish --no-config -i -c $(printf %q "$probe")" /dev/null)
    fi
    env -u CI XDG_CONFIG_HOME="$WORK/config" XDG_CACHE_HOME="$WORK/cache" \
        "${tty_cmd[@]}" </dev/null >/dev/null 2>&1 || return $?
    cat "$out_file"
}

start_notty_shell() {
    # Interactive by flag, but stdin is not a TTY (e.g. T3 Code's `fish -ilc` PATH probe).
    env -u CI XDG_CONFIG_HOME="$WORK/config" XDG_CACHE_HOME="$WORK/cache" \
        fish --no-config -i -c "$DRIFT_SCRIPT" </dev/null 2>&1
}

wait_for_cache() {
    for _ in $(seq 50); do
        [[ "$(cat "$WORK/cache/chezmoi-check" 2>/dev/null)" == "$1" ]] && return 0
        sleep 0.1
    done
    fail "cache never became '$1': $(cat "$WORK/cache/chezmoi-check" 2>/dev/null)"
}

# 1. Interactive shell with a real TTY: instant cached output + background refresh.
start=$SECONDS
out="$(start_tty_shell)" || fail "fish failed to start on TTY: $out"
(( SECONDS - start < 2 )) || fail "first start waited on the scan"
[[ -z "$out" ]] || fail "first start, with no previous result, printed: $out"
wait_for_cache "fresh -q"

echo 'previous summary' > "$WORK/cache/chezmoi-check"
rm -f "$WORK/ran"
start=$SECONDS
out="$(start_tty_shell)" || fail "fish failed to start on TTY: $out"
(( SECONDS - start < 2 )) || fail "start waited on the scan"
[[ "$out" == 'previous summary' ]] || fail "start didn't show the previous summary: $out"
wait_for_cache "fresh -q"
! compgen -G "$WORK/cache/chezmoi-check.*" >/dev/null || fail "left temp files: $(ls "$WORK/cache")"
echo 'PASS: interactive TTY startup shows the last summary instantly and refreshes it in the background'

# 2. Interactive shell without a TTY: silent and does not spawn a refresh.
echo 'cached banner' > "$WORK/cache/chezmoi-check"
rm -f "$WORK/ran"
out="$(start_notty_shell)" || fail "no-TTY interactive fish failed: $out"
[[ -z "$out" ]] || fail "no-TTY interactive start printed cached summary: $out"
sleep 0.3
[[ ! -e "$WORK/ran" ]] || fail "no-TTY interactive start spawned a background refresh"
[[ "$(cat "$WORK/cache/chezmoi-check")" == 'cached banner' ]] || fail "no-TTY interactive start modified cache"
! compgen -G "$WORK/cache/chezmoi-check.*" >/dev/null || fail "no-TTY interactive start left temp files"
echo 'PASS: interactive shell without a TTY stays silent and skips refresh'

# 3. CI=true: runs foreground chezmoi-check -q even without a TTY or interactive mode.
rm -f "$WORK/ran"
out="$(CI=true XDG_CONFIG_HOME="$WORK/config" XDG_CACHE_HOME="$WORK/cache" \
    fish --no-config -c "set -p fish_function_path '$WORK/config/fish/functions'; $DRIFT_SCRIPT" </dev/null 2>&1)" \
    || fail "CI=true fish failed: $out"
[[ "$out" == 'fresh -q' ]] || fail "CI=true didn't run foreground chezmoi-check -q: $out"
[[ -e "$WORK/ran" ]] || fail "CI=true didn't invoke chezmoi-check"
echo 'PASS: CI=true runs chezmoi-check -q in the foreground'
