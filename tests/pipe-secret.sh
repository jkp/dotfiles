#!/bin/bash
# Runs the 1password-cli skill's pipe-secret.sh against a fake op, and against
# fake files like those T3 Code's request_secret tool writes for
# `delivery: "file"`. It checks that:
# - the value reaches only the consumer's stdin;
# - a failed, hung or interrupted read never runs the consumer;
# - nothing is left on disk;
# - only a fresh file directly in T3's request directory is ever deleted.
#
#   ./tests/pipe-secret.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$HERE/dot_agents/skills/1password-cli/pipe-secret.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

SECRET="synthetic-$RANDOM-$RANDOM-value"
mkdir -p "$WORK/bin" "$WORK/nobin" "$WORK/tmp"
# The fake op reads the value from here, so it is not in any environment.
printf %s "$SECRET" > "$WORK/value"
# Fake op: logs each call, then behaves as $MODE says.
cat > "$WORK/bin/op" <<'EOF'
#!/bin/bash
echo "op $*" >> "$LOG"
case "$MODE" in
    ok) cat "$WORK/value" ;;
    refuse) cat "$WORK/value"; echo "[ERROR] authorization prompt dismissed" >&2; exit 1 ;;
    # Writes the value, starts a child, ignores TERM and never returns.
    hang) trap '' TERM; cat "$WORK/value"
          sleep 300 & echo $! > "$WORK/child.pid"; echo $$ > "$WORK/op.pid"; wait ;;
esac
EOF
# Fake consumer: records what it was given, then exits with $CONSUMER_EXIT
# (or hangs when it is "hang").
cat > "$WORK/bin/consumer" <<'EOF'
#!/bin/bash
echo "$$" > "$WORK/consumer.pid"
{ echo "argv $*"; env; } > "$WORK/consumer.ctx"
cat > "$WORK/consumer.stdin"
[[ ${CONSUMER_EXIT:-0} == hang ]] && exec sleep 300
exit "${CONSUMER_EXIT:-0}"
EOF
chmod +x "$WORK/bin/op" "$WORK/bin/consumer"

reset_case() { rm -f "$WORK"/*.pid "$WORK/consumer.ctx" "$WORK/consumer.stdin"; : > "$WORK/log"; }
# helper [VAR=value...] -- args...: runs the helper; status in $rc, output in
# $WORK/stdout and $WORK/stderr, wall time in $elapsed.
helper() {
    local vars=()
    while [[ $1 != -- ]]; do vars+=("$1"); shift; done; shift
    rc=0; SECONDS=0
    env -i PATH="$WORK/bin:/usr/bin:/bin" HOME="$WORK/home" TMPDIR="$WORK/tmp" LOG="$WORK/log" WORK="$WORK" \
        ${vars[@]+"${vars[@]}"} bash "$HELPER" "$@" \
        > "$WORK/stdout" 2> "$WORK/stderr" || rc=$?
    elapsed=$SECONDS
}
# A status the skill says to answer by asking the human for the secret.
prompts() { [[ $1 -eq 69 || $1 -eq 75 ]]; }
calls() { wc -l < "$WORK/log" | tr -d ' '; }
consumer_ran() { [[ -e "$WORK/consumer.ctx" ]]; }
assert_received() {
    [[ "$(cat "$WORK/consumer.stdin")" == "$SECRET" ]] || fail "$1: consumer didn't get the value on stdin"
    ! grep -qF "$SECRET" "$WORK/consumer.ctx" || fail "$1: value in the consumer's argv or environment"
}
assert_undisclosed() {
    ! grep -qF "$SECRET" "$WORK/stdout" "$WORK/stderr" "$WORK/log" || fail "$1: value disclosed"
    [[ -z "$(ls -A "$WORK/tmp")" ]] || fail "$1: left files in TMPDIR: $(ls -A "$WORK/tmp")"
}
assert_stopped() { # assert_stopped <case> <pid-file>...
    local c=$1 p; shift
    for p in "$@"; do ! kill -0 "$(cat "$WORK/$p.pid")" 2>/dev/null || fail "$c: left $p running"; done
}
# interrupt <pid-file> -- args...: starts the helper, TERMs it once <pid-file>
# appears, and leaves its status in $rc.
interrupt() {
    local ready=$1; shift 2
    env -i PATH="$WORK/bin:/usr/bin:/bin" HOME="$WORK/home" TMPDIR="$WORK/tmp" LOG="$WORK/log" WORK="$WORK" \
        MODE=hang CONSUMER_EXIT=hang bash "$HELPER" "$@" \
        > "$WORK/stdout" 2> "$WORK/stderr" &
    local h=$!
    for _ in $(seq 50); do [[ -s "$WORK/$ready.pid" ]] && break; sleep 0.1; done
    [[ -s "$WORK/$ready.pid" ]] || fail "interrupt: $ready never started"
    kill -TERM "$h"; rc=0; wait "$h" 2>/dev/null || rc=$?
}

# ---- op: one bounded read, piped to one consumer ----
REF=op://Vault/Item/token

reset_case; helper MODE=ok -- op "$REF" -- consumer --flag
[[ $rc -eq 0 ]] || fail "op success exited $rc: $(cat "$WORK/stderr")"
assert_received "op success"; assert_undisclosed "op success"
[[ $(calls) -eq 1 ]] || fail "op success: op ran $(calls) times"
echo "PASS: op success pipes the value to the consumer's stdin and leaves nothing behind"

for exit in 1 69 75; do
    reset_case; helper MODE=ok CONSUMER_EXIT=$exit -- op "$REF" -- consumer
    [[ $rc -ne 0 ]] && ! prompts $rc || fail "consumer exit $exit became helper exit $rc"
    [[ $(calls) -eq 1 ]] || fail "consumer exit $exit: op ran $(calls) times"
    assert_undisclosed "consumer exit $exit"
done
echo "PASS: a failing consumer stops without a prompt status or a retry"

reset_case; helper MODE=refuse -- op "$REF" -- consumer
[[ $rc -ne 0 ]] && ! prompts $rc || fail "refusal exited $rc"
! consumer_ran || fail "refusal ran the consumer with a partial value"
[[ $(calls) -eq 1 ]] || fail "refusal: op ran $(calls) times"
assert_undisclosed refusal
echo "PASS: refusal stops without running the consumer, retrying or prompting"

reset_case; helper MODE=hang -- op "$REF" -- consumer
[[ $rc -eq 75 ]] || fail "hang exited $rc, not the timeout status"
# The 15s budget is the requirement; 3s covers whole-second clocks and process startup.
(( elapsed < 18 )) || fail "hang took ${elapsed}s, over the 15s budget"
! consumer_ran || fail "hang ran the consumer with a partial value"
assert_stopped hang op child
[[ $(calls) -eq 1 ]] || fail "hang: op ran $(calls) times"
assert_undisclosed hang
echo "PASS: a hung op is killed with its children inside 15s, never retried, consumer never run"

reset_case; interrupt op -- op "$REF" -- consumer
[[ $rc -ne 0 ]] && ! prompts $rc || fail "interrupted read exited $rc"
! consumer_ran || fail "interrupted read ran the consumer"
assert_stopped "interrupted read" op child; assert_undisclosed "interrupted read"
echo "PASS: interrupting the read stops op and never runs the consumer"

reset_case
env -i PATH="$WORK/nobin:/usr/bin:/bin" bash -c 'command -v op' >/dev/null &&
    echo "SKIP: op is installed on this host, can't test it missing" || {
    rc=0
    env -i PATH="$WORK/nobin:/usr/bin:/bin" TMPDIR="$WORK/tmp" bash "$HELPER" op "$REF" -- true \
        > /dev/null 2>&1 || rc=$?
    [[ $rc -eq 69 ]] || fail "missing op exited $rc, not the unavailable status"
    echo "PASS: a missing op reports unavailable"
}

reset_case; helper MODE=ok OP_SERVICE_ACCOUNT_TOKEN=ambient -- op "$REF" -- consumer
[[ $rc -ne 0 ]] && ! prompts $rc || fail "ambient token exited $rc"
[[ $(calls) -eq 0 ]] || fail "ambient token: op ran anyway"
! consumer_ran || fail "ambient token ran the consumer"
echo "PASS: an ambient service-account token stops the read"

# ---- file: a T3 request_secret file, piped to one consumer, then gone ----
# T3 Code's request directory under the dummy HOME (its default T3CODE_HOME).
REQ="$WORK/home/.t3/userdata/secrets/files"
mkdir -p "$REQ"; chmod 700 "$REQ"
NAME=0123456789abcdef0123456789abcdef
fake_file() { (umask 077; printf %s "$SECRET" > "$1"); }
request_file() { fake_file "$REQ/$NAME"; }

reset_case; request_file; helper -- file "$REQ/$NAME" -- consumer
[[ $rc -eq 0 ]] || fail "file success exited $rc: $(cat "$WORK/stderr")"
assert_received "file success"; assert_undisclosed "file success"
[[ ! -e "$REQ/$NAME" ]] || fail "file success left the request file"
echo "PASS: a request file goes to the consumer's stdin and is deleted"

for exit in 1 69 75; do
    reset_case; request_file; helper CONSUMER_EXIT=$exit -- file "$REQ/$NAME" -- consumer
    [[ $rc -ne 0 ]] && ! prompts $rc || fail "file consumer exit $exit became helper exit $rc"
    [[ ! -e "$REQ/$NAME" ]] || fail "file consumer exit $exit left the request file"
    assert_undisclosed "file consumer exit $exit"
done
echo "PASS: a failing consumer still deletes the request file and never asks for a prompt"

reset_case; request_file; interrupt consumer -- file "$REQ/$NAME" -- consumer
[[ $rc -ne 0 ]] && ! prompts $rc || fail "interrupted file exited $rc"
[[ ! -e "$REQ/$NAME" ]] || fail "interrupt left the request file"
assert_stopped "interrupted file" consumer; assert_undisclosed "interrupted file"
echo "PASS: interrupting the consumer stops it, with the request file already gone"

# Files that are not a fresh request file are never read, used or deleted.
refused() { # refused <case> <path>
    reset_case; helper -- file "$2" -- consumer
    [[ $rc -ne 0 ]] && ! prompts $rc || fail "$1 exited $rc"
    ! consumer_ran || fail "$1 ran the consumer"
    [[ -e "$2" ]] || fail "$1 was deleted"
    assert_undisclosed "$1"
}
request_file; ln -s "$REQ/$NAME" "$REQ/fedcba9876543210fedcba9876543210"
refused symlink "$REQ/fedcba9876543210fedcba9876543210"
[[ -e "$REQ/$NAME" ]] || fail "symlink: its target was deleted"
rm -f "$REQ"/*
request_file; mv "$REQ/$NAME" "$REQ/not-a-request"; refused "unexpected name" "$REQ/not-a-request"
rm -f "$REQ"/*
request_file; chmod 644 "$REQ/$NAME"; refused "mode 644" "$REQ/$NAME"
rm -f "$REQ"/*
request_file; touch -t 202001010000 "$REQ/$NAME"; refused stale "$REQ/$NAME"
rm -f "$REQ"/*
request_file; chmod 755 "$REQ"; refused "shared directory" "$REQ/$NAME"
chmod 700 "$REQ"; rm -f "$REQ"/*
echo "PASS: symlinks, other names, wider modes, stale files and shared directories are left alone"

# A valid-looking file anywhere but directly in T3's request directory is
# someone else's: never read, used or deleted.
OTHER="$WORK/other"
mkdir -p "$OTHER"; chmod 700 "$OTHER"
fake_file "$OTHER/$NAME"; refused "another private directory" "$OTHER/$NAME"
ln -s "$OTHER" "$REQ/linked"; refused "a symlinked directory inside the request directory" "$REQ/linked/$NAME"
rm "$REQ/linked"; rm -f "$OTHER"/*
mkdir -m 700 "$REQ/nested"; fake_file "$REQ/nested/$NAME"
refused "a subdirectory of the request directory" "$REQ/nested/$NAME"
rm -rf "$REQ/nested"
request_file; reset_case; helper T3CODE_HOME="$WORK/elsewhere" -- file "$REQ/$NAME" -- consumer
[[ $rc -ne 0 ]] && ! prompts $rc || fail "another T3CODE_HOME exited $rc"
! consumer_ran || fail "another T3CODE_HOME ran the consumer"
[[ -e "$REQ/$NAME" ]] || fail "another T3CODE_HOME deleted a file outside its request directory"
rm -f "$REQ"/*
echo "PASS: only direct children of T3's own request directory are ever read or deleted"
