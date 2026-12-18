#!/bin/bash
# worktree-sweep reaches every fleet machine: tkol as a pitchfork job, the Linux coord
# hosts (.chezmoidata.yaml coord.hosts) as a user systemd timer. Nothing else gets it.
#
#   ./tests/worktree-sweep-hosts.sh
set -euo pipefail

# shellcheck disable=SC2046 # under a git hook, GIT_DIR and friends would point the fixture repo here
unset $(git rev-parse --local-env-vars)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n[data]\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
cz() { # cz <os> <hostname> -- <chezmoi args>
    local os="$1" host="$2"
    shift 3
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}}" "$@" </dev/null
}
bin=.local/bin/worktree-sweep
units=".config/systemd/user/worktree-sweep.service .config/systemd/user/worktree-sweep.timer"
enabler=worktree-sweep-timer.sh
pitchfork_jobs() { cz "$1" "$2" -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")"; }

# tkol: the script and its pitchfork job, no systemd units.
cz darwin tkol -- managed --include files | grep -qx "$bin" || fail "tkol doesn't get $bin"
pitchfork_jobs darwin tkol | grep -A1 '^\[daemons\.worktree-sweep\]' | grep -q "$bin --execute" || fail "tkol has no pitchfork job running $bin"
for u in $units; do
    if cz darwin tkol -- managed --include files | grep -qx "$u"; then fail "tkol gets $u"; fi
done

# Every Linux coord host: the script, a persistent daily timer running it with gh on PATH, and its enabler.
hosts="$(cz linux probe -- execute-template '{{ range $h, $_ := .coord.hosts }}{{ $h }} {{ end }}')"
linux=0
for host in $hosts; do
    [ "$host" != tkol ] || continue
    linux=$((linux + 1))
    managed="$(cz linux "$host" -- managed --include files)"
    for f in $bin $units; do grep -qx "$f" <<<"$managed" || fail "$host doesn't get $f"; done
    cz linux "$host" -- cat "$WORK/home/.config/systemd/user/worktree-sweep.timer" | grep -qx 'Persistent=true' || fail "$host's timer isn't persistent"
    service="$(cz linux "$host" -- cat "$WORK/home/.config/systemd/user/worktree-sweep.service")"
    grep -qx 'ExecStart=/usr/bin/python3 %h/.local/bin/worktree-sweep --execute' <<<"$service" || fail "$host's service doesn't run the sweep: $service"
    grep -q '^Environment=PATH=%h/.local/share/mise/shims:' <<<"$service" || fail "$host's service can't find gh: $service"
    cz linux "$host" -- managed --include scripts | grep -qx "$enabler" || fail "$host doesn't enable the timer"
    if pitchfork_jobs linux "$host" | grep -q worktree-sweep; then fail "$host runs a pitchfork job"; fi
done
[ "$linux" -ge 1 ] || fail "no Linux coord hosts found in: $hosts"

# Machines outside the fleet get none of it.
for machine in "linux some-box" "darwin some-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    set -- $machine
    if cz "$1" "$2" -- managed --include files | grep -qxE "$bin|${units// /|}"; then fail "$machine gets the sweep"; fi
    [ -z "$(cz "$1" "$2" -- execute-template "$(cat "$HERE/run_onchange_after_$enabler.tmpl")")" ] || fail "$machine enables the timer"
    if pitchfork_jobs "$1" "$2" | grep -q worktree-sweep; then fail "$machine runs the pitchfork job"; fi
done
echo "PASS: worktree-sweep reaches tkol (pitchfork) and every Linux coord host (systemd)"
