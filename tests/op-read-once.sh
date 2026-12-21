#!/bin/bash
# The 1password-cli skill's op-read-once.sh against a fake op: a hung op is
# killed within the 15s budget, failures leave no value behind, and the value
# reaches only the destination file.
#
#   ./tests/op-read-once.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$HERE/dot_agents/skills/1password-cli/op-read-once.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

SECRET="synthetic-$RANDOM-$RANDOM-value"
mkdir -p "$WORK/bin" "$WORK/nobin" "$WORK/out"
# Fake op: logs each call, then behaves as $MODE says.
cat > "$WORK/bin/op" <<'EOF'
#!/bin/bash
echo "op $*" >> "$LOG"
case "$MODE" in
    ok) printf %s "$SECRET" ;;
    refuse) printf %s "$SECRET"; echo "[ERROR] authorization prompt dismissed" >&2; exit 1 ;;
    # Writes the value, starts a child, ignores TERM and never returns.
    hang) trap '' TERM; printf %s "$SECRET"
          sleep 300 & echo $! > "$WORK/child.pid"; echo $$ > "$WORK/op.pid"; wait ;;
esac
EOF
chmod +x "$WORK/bin/op"

# run <mode> [VAR=value...]: runs the helper; status in $rc, output in
# $WORK/stdout and $WORK/stderr, wall time in $elapsed.
run() {
    local mode=$1; shift
    : > "$WORK/log"; rc=0; SECONDS=0
    env -i PATH="$WORK/bin:/usr/bin:/bin" LOG="$WORK/log" WORK="$WORK" MODE="$mode" \
        SECRET="$SECRET" "$@" bash "$HELPER" op://Vault/Item/token "$WORK/out/dest" \
        > "$WORK/stdout" 2> "$WORK/stderr" || rc=$?
    elapsed=$SECONDS
}
calls() { wc -l < "$WORK/log" | tr -d ' '; }
assert_undisclosed() { ! grep -qF "$SECRET" "$WORK/stdout" "$WORK/stderr" "$WORK/log" || fail "$1: value disclosed"; }
no_leftovers() { [[ -z "$(ls -A "$WORK/out" | grep -v '^dest$' || true)" ]] || fail "$1: temp file left: $(ls -A "$WORK/out")"; }

run ok
[[ $rc -eq 0 ]] || fail "success exited $rc: $(cat "$WORK/stderr")"
[[ "$(cat "$WORK/out/dest")" == "$SECRET" ]] || fail "success: destination doesn't hold the value"
perm=$(stat -c %a "$WORK/out/dest" 2>/dev/null || stat -f %Lp "$WORK/out/dest")
[[ $perm == 600 ]] || fail "success: destination mode is $perm, not 600"
[[ $(calls) -eq 1 ]] || fail "success: op ran $(calls) times"
assert_undisclosed success; no_leftovers success
echo "PASS: success writes the value only to a mode-600 destination"

echo previous > "$WORK/out/dest"
run refuse
[[ $rc -ne 0 && $rc -ne 69 && $rc -ne 75 ]] || fail "refusal exited $rc, which says to prompt"
[[ "$(cat "$WORK/out/dest")" == previous ]] || fail "refusal changed the existing destination"
[[ $(calls) -eq 1 ]] || fail "refusal: op ran $(calls) times"
assert_undisclosed refusal; no_leftovers refusal
echo "PASS: refusal stops without retrying, prompting or touching the destination"

rm -f "$WORK/out/dest"
run hang
[[ $rc -eq 75 ]] || fail "hang exited $rc, not the timeout status"
# The 15s budget is the requirement; 3s covers whole-second clocks and process startup.
(( elapsed < 18 )) || fail "hang took ${elapsed}s, over the 15s budget"
[[ ! -e "$WORK/out/dest" ]] || fail "hang wrote a destination"
for p in op child; do
    ! kill -0 "$(cat "$WORK/$p.pid")" 2>/dev/null || fail "hang left the $p process running"
done
[[ $(calls) -eq 1 ]] || fail "hang: op ran $(calls) times"
assert_undisclosed hang; no_leftovers hang
echo "PASS: a hung op is killed with its children inside 15s and never retried"

rm -f "$WORK/op.pid" "$WORK/child.pid"
env -i PATH="$WORK/bin:/usr/bin:/bin" LOG="$WORK/log" WORK="$WORK" MODE=hang SECRET="$SECRET" \
    bash "$HELPER" op://Vault/Item/token "$WORK/out/dest" > /dev/null 2>&1 &
helper=$!
for _ in $(seq 50); do [[ -s "$WORK/op.pid" ]] && break; sleep 0.1; done
[[ -s "$WORK/op.pid" ]] || fail "interrupt: op never started"
kill -TERM "$helper"; wait "$helper" 2>/dev/null || true
for p in op child; do
    ! kill -0 "$(cat "$WORK/$p.pid")" 2>/dev/null || fail "interrupted helper left the $p process running"
done
no_leftovers interrupt
echo "PASS: interrupting the helper stops op too"

env -i PATH="$WORK/nobin:/usr/bin:/bin" bash -c 'command -v op' >/dev/null &&
    echo "SKIP: op is installed on this host, can't test it missing" || {
    rc=0
    env -i PATH="$WORK/nobin:/usr/bin:/bin" bash "$HELPER" op://Vault/Item/token "$WORK/out/dest" \
        > /dev/null 2>&1 || rc=$?
    [[ $rc -eq 69 ]] || fail "missing op exited $rc, not the unavailable status"
    echo "PASS: a missing op reports unavailable"
}

run ok OP_SERVICE_ACCOUNT_TOKEN=ambient
[[ $rc -ne 0 && $rc -ne 69 && $rc -ne 75 ]] || fail "ambient token exited $rc, which says to proceed or prompt"
[[ $(calls) -eq 0 ]] || fail "ambient token: op ran anyway"
[[ ! -e "$WORK/out/dest" ]] || fail "ambient token wrote a destination"
echo "PASS: an ambient service-account token stops the read"
