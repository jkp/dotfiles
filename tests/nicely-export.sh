#!/bin/bash
# shellcheck disable=SC2016 # the stubs and sed pattern below are literal text, expanded by the stubs or never
# The nicely event export (.chezmoidata.yaml nicelyExport) reaches only its listed hosts: tkol as a
# pitchfork job, orchestra as a user systemd timer. Its helper fails loudly without the exporter and
# never lets the exporter's stdout (records, under --dry-run) reach a scheduler log. Only those hosts' global
# git config opts them into Supertest's Moon report hook export (supertest.devNicelyHost).
#
#   ./tests/nicely-export.sh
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
bin=.local/bin/export-nicely-events
units=".config/systemd/user/nicely-export.service .config/systemd/user/nicely-export.timer"
enabler=nicely-export-timer.sh
gitcfg() { # gitcfg <os> <hostname> <key>: the key's value in the host's effective global git config
    local h="$WORK/git-$2"
    mkdir -p "$h"
    cz "$1" "$2" -- cat "$WORK/home/.gitconfig" >"$h/.gitconfig"
    HOME="$h" GIT_CONFIG_GLOBAL="$h/.gitconfig" GIT_CONFIG_NOSYSTEM=1 git config --global --get "$3" || [ $? -eq 1 ]
}
pitchfork_jobs() { cz "$1" "$2" -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")"; }

# Both hosts get a helper that parses; tkol schedules it under pitchfork and has no systemd units.
for host in "darwin tkol" "linux orchestra"; do
    # shellcheck disable=SC2086 # two words: os hostname
    cz $host -- managed --include files | grep -qx "$bin" || fail "$host doesn't get $bin"
    # shellcheck disable=SC2086
    cz $host -- cat "$WORK/home/$bin" | bash -n || fail "$host's helper isn't valid bash"
    # shellcheck disable=SC2086
    [ "$(gitcfg $host supertest.devNicelyHost)" = "${host#* }" ] || fail "$host's git config doesn't opt it into the hook export"
    # shellcheck disable=SC2086
    [ "$(gitcfg $host supertest.agentHandle)" = jamie ] || fail "$host's git config loses supertest.agentHandle"
done
for job in nicely-export nicely-export-early; do
    pitchfork_jobs darwin tkol | grep -A1 "^\[daemons\.$job\]" |
        grep -qx "run = \"$(cz darwin tkol -- execute-template '{{ .chezmoi.homeDir }}')/$bin\"" || fail "tkol's $job job doesn't run the helper"
done
for u in $units; do
    if cz darwin tkol -- managed --include files | grep -qx "$u"; then fail "tkol gets $u"; fi
done

# orchestra runs a persistent daily timer, enabled by its script.
for u in $units; do cz linux orchestra -- managed --include files | grep -qx "$u" || fail "orchestra doesn't get $u"; done
cz linux orchestra -- cat "$WORK/home/.config/systemd/user/nicely-export.timer" | grep -qx 'Persistent=true' || fail "orchestra's timer isn't persistent"
cz linux orchestra -- cat "$WORK/home/.config/systemd/user/nicely-export.service" | grep -qx "ExecStart=%h/$bin" ||
    fail "orchestra's service doesn't run the helper"
cz linux orchestra -- managed --include scripts | grep -qx "$enabler" || fail "orchestra doesn't enable the timer"

# Everything else gets none of it.
for machine in "linux supertest-dev-01" "linux some-box" "darwin some-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    set -- $machine
    if cz "$1" "$2" -- managed --include files | grep -qxE "$bin|${units// /|}"; then fail "$machine gets the export"; fi
    [ -z "$(cz "$1" "$2" -- execute-template "$(cat "$HERE/run_onchange_after_$enabler.tmpl")")" ] || fail "$machine enables the timer"
    if pitchfork_jobs "$1" "$2" | grep -q nicely-export; then fail "$machine runs the pitchfork job"; fi
    [ -z "$(gitcfg "$1" "$2" supertest.devNicelyHost)" ] || fail "$machine's git config opts it into the hook export"
    [ "$(gitcfg "$1" "$2" supertest.agentHandle)" = jamie ] || fail "$machine's git config loses supertest.agentHandle"
done

# Run this OS's helper (its real timeout: GNU timeout on Linux, Homebrew's gtimeout on macOS) against a
# synthetic home: a stub mise and a stub exporter that prints a record.
if [ "$(uname)" = Darwin ]; then native="darwin tkol"; else native="linux orchestra"; fi
# shellcheck disable=SC2086 # two words: os hostname
cz $native -- cat "$WORK/home/$bin" >"$WORK/helper"
fake="$WORK/fake"
checkout="$(sed -n 's|^checkout="\$HOME/\(.*\)"$|\1|p' "$WORK/helper")"
[ -n "$checkout" ] || fail "can't find the helper's checkout"
mkdir -p "$fake/.local/bin" "$fake/$checkout/tools/repo-scripts/.venv/bin"
printf '#!/bin/bash\n[ "$1" = x ] && [ "$2" = -- ] || exit 99\nshift 2\nexec "$@"\n' >"$fake/.local/bin/mise"
printf '#!/bin/bash\necho "$*" >"$HOME/args"\nread -r _ && echo stdin >"$HOME/args"\necho "{\\"record\\":1}"\necho exporter-error >&2\nexit "${STUB_EXIT:-0}"\n' \
    >"$fake/$checkout/tools/repo-scripts/.venv/bin/python"
chmod +x "$fake/.local/bin/mise" "$fake/$checkout/tools/repo-scripts/.venv/bin/python"
run() { HOME="$fake" bash "$WORK/helper" >"$WORK/out" 2>"$WORK/err" <<<"terminal input"; }

# Without the exporter module (supertest-ai/supertest not yet synced), it fails naming what's missing.
if run; then fail "the helper succeeds without the exporter module"; fi
grep -q 'export_dev_nicely_events.py' "$WORK/err" || fail "the missing exporter isn't named: $(cat "$WORK/err")"
[ ! -e "$fake/args" ] || fail "the exporter ran without its module"

mkdir -p "$fake/$checkout/tools/repo-scripts/src/supertest_repo_scripts"
touch "$fake/$checkout/tools/repo-scripts/src/supertest_repo_scripts/export_dev_nicely_events.py"
run || fail "the helper fails with its prerequisites: $(cat "$WORK/err")"
[ "$(cat "$fake/args")" = "-m supertest_repo_scripts.export_dev_nicely_events --host ${native#* }" ] ||
    fail "the exporter got: $(cat "$fake/args")"
[ ! -s "$WORK/out" ] || fail "exporter stdout reaches the log: $(cat "$WORK/out")"
grep -qx exporter-error "$WORK/err" || fail "exporter errors don't reach the log"
if STUB_EXIT=1 run; then fail "an exporter failure doesn't fail the run"; fi
echo "PASS: nicely-export reaches only tkol (pitchfork) and orchestra (systemd), fails loudly and keeps records out of logs"
