#!/usr/bin/env bash
# Hand a credential the human already authorized to one command's stdin, and
# leave no copy of it behind. SKILL.md says what each exit status means.
#
#   bash pipe-secret.sh op   op://<vault>/<item>/<field> -- <command> [args...]
#   bash pipe-secret.sh file <T3 request_secret file>    -- <command> [args...]
#
# op:   one `op read` with a 15-second wall limit (on macOS it can wait forever
#       on an unseen Touch ID prompt). The value is read into memory through a
#       FIFO, never written to disk, and <command> runs only after a complete,
#       successful read. No retries.
# file: the file T3 Code's request_secret tool wrote for `delivery: "file"`,
#       directly in ${T3CODE_HOME:-~/.t3}/userdata/secrets/files. It must be
#       fresh and private; it is opened, deleted, and only then given to
#       <command>, so it is gone whatever <command> does. Any other path or
#       layout is refused and left untouched.
#
# The value never goes to argv, the environment, stdout or stderr.
set -u
set +x # xtrace would print the value
TIMEOUT_SECONDS=15
REQUEST_MAX_AGE_MINUTES=60

usage() {
    echo "usage: pipe-secret.sh op op://<vault>/<item>/<field> -- <command> [args...]" >&2
    echo "       pipe-secret.sh file <request-file> -- <command> [args...]" >&2
    exit 64
}
stop() { echo "pipe-secret: $*. Stop; do not retry, prompt or route around it." >&2; exit 1; }

# Runs "$@" with stdin from fd 3 in the background, so an interrupt reaches the
# trap. A failing command exits 1 here, never 69 or 75, the statuses that ask
# the human for the secret.
consume() {
    "$@" <&3 3<&- &
    consumer=$!
    exec 3<&-
    trap 'kill -TERM "$consumer" 2>/dev/null; exit 130' INT TERM HUP
    wait "$consumer"
    local rc=$?
    (( rc == 0 )) || stop "$1 failed (exit $rc) after receiving the secret"
}

read_op() { # read_op <ref> <command...>
    local ref=$1; shift
    # This is the human's own authorized read; an ambient service-account or
    # Connect token would read as a different identity.
    [[ -z ${OP_SERVICE_ACCOUNT_TOKEN:-}${OP_CONNECT_TOKEN:-} ]] ||
        stop "a service-account or Connect token is set; this reads only as the signed-in user"
    command -v op >/dev/null 2>&1 || {
        echo "pipe-secret: unavailable: the 1Password CLI (op) is not installed" >&2
        exit 69
    }

    # Holds only a FIFO: the value passes through the kernel, never the disk.
    fifo_dir=$(umask 077 && mktemp -d) || stop "could not make a private FIFO"
    trap 'rm -rf "$fifo_dir"' EXIT
    mkfifo "$fifo_dir/value" || stop "could not make a private FIFO"

    SECONDS=0
    # Own process group, so a hung op and its children die together.
    set -m
    op read --no-newline "$ref" >"$fifo_dir/value" </dev/null &
    pid=$!
    set +m
    stop_op() { kill -TERM -- "-$pid" 2>/dev/null; sleep 1; kill -KILL -- "-$pid" 2>/dev/null; }
    trap 'stop_op; exit 130' INT TERM HUP

    local value= rest=
    exec 4<"$fifo_dir/value"
    # One second of the budget is kept for stopping op.
    IFS= read -r -d '' -t $(( TIMEOUT_SECONDS - 1 )) -u 4 value
    while kill -0 "$pid" 2>/dev/null && (( SECONDS < TIMEOUT_SECONDS - 1 )); do sleep 0.2; done
    if kill -0 "$pid" 2>/dev/null; then
        value=
        stop_op; wait "$pid" 2>/dev/null
        echo "pipe-secret: timed out after ${TIMEOUT_SECONDS}s (likely an unanswered Touch ID prompt); op was stopped and nothing was used" >&2
        exit 75
    fi
    local rc=0
    wait "$pid" || rc=$?
    (( rc == 0 )) || { value=; stop "op failed (exit $rc): refused, denied, not permitted, missing or ambiguous item, or unknown; nothing was used"; }
    # op exited 0, so all it wrote is in the pipe: collect what a timed-out read missed.
    IFS= read -r -d '' -t 1 -u 4 rest
    value+=$rest rest=
    exec 4<&-
    trap - INT TERM HUP

    # printf is a builtin: the value goes down the pipe without reaching argv.
    exec 3< <(printf %s "$value")
    value=
    consume "$@"
}

# same_file <path> <&fd: true when the open descriptor (fstat) and the path
# (lstat, not followed) are the same regular file by device and inode. One
# process does both; macOS stat on /dev/fd/N reports a different device.
same_file() {
    perl -e 'my @fd = stat STDIN; my @path = lstat $ARGV[0];
        exit !(@fd && @path && -f _ && $fd[0] == $path[0] && $fd[1] == $path[1])' "$1"
}

read_request_file() { # read_request_file <file> <command...>
    local file=$1 name=${1##*/} req_dir dir uid
    shift
    # Only T3 Code's own request directory, resolved through any symlinks. Any
    # other layout fails closed.
    req_dir=$(cd -P -- "${T3CODE_HOME:-${HOME:-}/.t3}/userdata/secrets/files" 2>/dev/null && pwd -P) ||
        stop "no T3 Code request directory at ${T3CODE_HOME:-~/.t3}/userdata/secrets/files; this layout is not supported, and $file was not read or deleted"
    dir=$(cd -P -- "$(dirname -- "$file")" 2>/dev/null && pwd -P)
    [[ -n $dir && $dir == "$req_dir" ]] ||
        stop "$file is not directly in T3 Code's request directory; it was not read or deleted"
    file=$req_dir/$name
    uid=$(id -u)
    # Only the fresh, private, single-link file T3 wrote (32 hex chars, mode
    # 600, in a mode-700 directory, both ours) may be read and deleted.
    [[ ${#name} -eq 32 && $name != *[!0-9a-f]* ]] &&
        [[ -n $(find "$file" -maxdepth 0 -type f -user "$uid" -perm 600 -links 1 \
            -mmin -"$REQUEST_MAX_AGE_MINUTES" 2>/dev/null) ]] &&
        [[ -n $(find "$req_dir" -maxdepth 0 -type d -user "$uid" -perm 700 2>/dev/null) ]] ||
        stop "$file is not a fresh private T3 request file; it was not read or deleted"

    exec 3<"$file" || stop "could not open $file"
    # Delete only the file that was opened, not one swapped in since the checks.
    same_file "$file" <&3 ||
        stop "$file changed while it was opened (or perl could not check it); it was not used or deleted"
    rm -f -- "$file" || stop "could not delete $file, so it was not used"
    consume "$@"
}

[[ $# -ge 4 && $3 == -- ]] || usage
case $1 in
    op) [[ $2 == op://* ]] || usage; read_op "$2" "${@:4}" ;;
    file) read_request_file "$2" "${@:4}" ;;
    *) usage ;;
esac
