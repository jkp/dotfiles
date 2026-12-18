#!/bin/bash
# The nicely event shipper (.chezmoidata.yaml nicelyShip) reaches only its listed hosts: tkol as a
# pitchfork job, orchestra as a user systemd timer, each running the helper from that host's checkout.
#
#   ./tests/nicely-ship.sh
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
bin=.local/bin/ship-nicely-events
units=".config/systemd/user/nicely-ship.service .config/systemd/user/nicely-ship.timer"
enabler=nicely-ship-timer.sh

# The helper ships this host's events to the supertest repo, from the host's own checkout.
for want in "darwin tkol Work/tinyteam/verity" "linux orchestra Development/supertest"; do
    # shellcheck disable=SC2086 # three words: os hostname checkout
    set -- $want
    cz "$1" "$2" -- managed --include files | grep -qx "$bin" || fail "$1 $2 doesn't get $bin"
    cz "$1" "$2" -- cat "$WORK/home/$bin" >"$WORK/script"
    bash -n "$WORK/script" || fail "$2's helper isn't valid bash"
    grep -qx "checkout=\"\$HOME/$3\"" "$WORK/script" || fail "$2's helper doesn't run from $3: $(cat "$WORK/script")"
    grep -qx -- '    --repo supertest-ai/supertest \\' "$WORK/script" || fail "$2's helper doesn't ship to supertest-ai/supertest"
    grep -qx -- "    --host $2 \\\\" "$WORK/script" || fail "$2's helper doesn't ship as host $2"
done

# tkol schedules it under pitchfork; no systemd units there.
jobs="$(cz darwin tkol -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")")"
grep -A2 '^\[daemons\.nicely-ship\]' <<<"$jobs" |
    grep -qx "run = \"$(cz darwin tkol -- execute-template '{{ .chezmoi.homeDir }}')/$bin\"" || fail "tkol's pitchfork job doesn't run the helper: $jobs"
for u in $units; do
    if cz darwin tkol -- managed --include files | grep -qx "$u"; then fail "tkol gets $u"; fi
done

# orchestra runs a persistent daily timer, enabled by its script.
for u in $units; do cz linux orchestra -- managed --include files | grep -qx "$u" || fail "orchestra doesn't get $u"; done
cz linux orchestra -- cat "$WORK/home/.config/systemd/user/nicely-ship.timer" | grep -qx 'Persistent=true' || fail "orchestra's timer isn't persistent"
cz linux orchestra -- cat "$WORK/home/.config/systemd/user/nicely-ship.service" | grep -qx 'ExecStart=%h/.local/bin/ship-nicely-events' ||
    fail "orchestra's service doesn't run the helper"
cz linux orchestra -- managed --include scripts | grep -qx "$enabler" || fail "orchestra doesn't enable the timer"

# Everything else gets none of it.
for machine in "linux supertest-dev-01" "linux some-box" "darwin some-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    set -- $machine
    if cz "$1" "$2" -- managed --include files | grep -qxE "$bin|${units// /|}"; then fail "$machine gets the shipper"; fi
    [ -z "$(cz "$1" "$2" -- execute-template "$(cat "$HERE/run_onchange_after_$enabler.tmpl")")" ] || fail "$machine enables the timer"
    if cz "$1" "$2" -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")" | grep -q nicely-ship; then
        fail "$machine runs the pitchfork job"
    fi
done
echo "PASS: nicely-ship reaches only tkol (pitchfork) and orchestra (systemd)"
