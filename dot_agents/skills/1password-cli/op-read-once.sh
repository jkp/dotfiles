#!/usr/bin/env bash
# One bounded `op read` of a credential the human already authorized, for an
# interactive agent. On macOS `op` can wait forever on a Touch ID prompt nobody
# sees; this gives it 15 seconds of wall time, kills it if it hangs, never retries.
#
#   bash op-read-once.sh op://<vault>/<item>/<field> <dest-file>
#
# The value goes only to <dest-file> (mode 600, replaced atomically), never to
# argv, stdout or stderr. SKILL.md says what each exit status means and what to do.
set -u
TIMEOUT_SECONDS=15

[[ $# -eq 2 && $1 == op://* && -n $2 ]] || {
    echo "usage: op-read-once.sh op://<vault>/<item>/<field> <dest-file>" >&2
    exit 64
}
ref=$1 dest=$2

# This is for the human's own authorized read. An ambient service-account or
# Connect token would read as a different identity than the one authorized.
if [[ -n ${OP_SERVICE_ACCOUNT_TOKEN:-}${OP_CONNECT_TOKEN:-} ]]; then
    echo "op-read-once: a service-account or Connect token is set; this helper reads only as the signed-in user. Stop." >&2
    exit 1
fi
command -v op >/dev/null 2>&1 || {
    echo "op-read-once: unavailable: the 1Password CLI (op) is not installed" >&2
    exit 69
}

dir=$(dirname -- "$dest")
[[ -d $dir ]] || { echo "op-read-once: destination directory $dir does not exist" >&2; exit 64; }
tmp=$(umask 077 && mktemp "$dir/.op-read-once.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT

# Own process group, so a hung op and its children die together on timeout.
set -m
op read --no-newline "$ref" >"$tmp" </dev/null &
pid=$!
set +m
stop_op() { kill -TERM -- "-$pid" 2>/dev/null; sleep 1; kill -KILL -- "-$pid" 2>/dev/null; }
# Its own group no longer hears the caller's interrupts; pass them on.
trap 'stop_op; exit 130' INT TERM HUP

SECONDS=0
while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS >= TIMEOUT_SECONDS - 1 )); then
        stop_op
        wait "$pid" 2>/dev/null
        echo "op-read-once: timed out after ${TIMEOUT_SECONDS}s (likely an unanswered Touch ID prompt); op was stopped" >&2
        exit 75
    fi
    sleep 0.2
done
wait "$pid"
rc=$?

if (( rc != 0 )); then
    echo "op-read-once: op failed (exit $rc): refused, denied, not permitted, missing or ambiguous item, or unknown. Stop; do not retry or route around it." >&2
    exit 1
fi
mv -f -- "$tmp" "$dest" || exit 1
echo "op-read-once: wrote $dest"
