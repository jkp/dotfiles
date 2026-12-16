#!/bin/bash
# The Colima LaunchAgent only exists where colima is installed: machines used
# as a control surface (no containers) get neither the agent nor its loader.
#
#   ./tests/colima-agent.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
[[ "$(uname)" == Darwin ]] || { echo "SKIP: colima agent is macOS-only"; exit 0; }

CHEZMOI="$(command -v chezmoi)"
mkdir -p "$WORK/bin" "$WORK/home"
printf '#!/bin/sh\n' > "$WORK/bin/colima" && chmod +x "$WORK/bin/colima"
managed() {
    PATH="$1:/usr/bin:/bin" "$CHEZMOI" --source "$HERE" --destination "$WORK/home" \
        --config "$WORK/none.toml" managed --include=files,scripts --exclude=encrypted
}

with="$(managed "$WORK/bin")"
grep -qx 'Library/LaunchAgents/co.kirkconsulting.colima.plist' <<<"$with" || fail "colima installed, but no agent: $with"
grep -q 'load-colima.sh' <<<"$with" || fail "colima installed, but no loader script"
PATH="$WORK/bin:/usr/bin:/bin" "$CHEZMOI" --source "$HERE" --destination "$WORK/home" --config "$WORK/none.toml" \
    cat "$WORK/home/Library/LaunchAgents/co.kirkconsulting.colima.plist" | grep -q "<string>$WORK/bin/colima</string>" ||
    fail "agent doesn't run the installed colima"
echo "PASS: with colima installed, the agent runs that colima and is loaded"

PATH="$WORK/bin:/usr/bin:/bin" "$CHEZMOI" --source "$HERE" --destination "$WORK/home" --config "$WORK/none.toml" \
    cat "$WORK/home/Library/LaunchAgents/co.kirkconsulting.colima.plist" | grep -q '<string>--mount-inotify=false</string>' ||
    fail "agent forwards file events from all of ~ into the VM"
echo "PASS: the agent starts colima without file-event forwarding"

# Reloading the agent stops the VM before the new job starts: a `colima start -f`
# that finds the VM still up exits 0 at once, and launchd then never restarts it.
mkdir -p "$WORK/stubs" "$WORK/home/Library/LaunchAgents"
for t in launchctl colima brew; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n[ "$1 $2" = "print gui/%s/co.kirkconsulting.colima" ] && exit 1\nexit 0\n' "$t" "$WORK" "$(id -u)" > "$WORK/stubs/$t"
    chmod +x "$WORK/stubs/$t"
done
PATH="$WORK/bin:/usr/bin:/bin" "$CHEZMOI" --source "$HERE" --destination "$WORK/home" --config "$WORK/none.toml" \
    execute-template < "$HERE/run_onchange_after_load-colima.sh.tmpl" > "$WORK/loader.sh"
HOME="$WORK/home" PATH="$WORK/stubs:/usr/bin:/bin" bash "$WORK/loader.sh" || fail "loader failed: $(cat "$WORK/calls")"
order="$(grep -nE '^launchctl bootout|^colima stop|^launchctl bootstrap' "$WORK/calls" | cut -d' ' -f1-2 | tr '\n' ',')"
[[ "$order" =~ ^[0-9]+:launchctl\ bootout,[0-9]+:colima\ stop,[0-9]+:launchctl\ bootstrap,$ ]] ||
    fail "reload doesn't stop the VM between bootout and bootstrap: $(cat "$WORK/calls")"
echo "PASS: reloading the agent stops the VM before starting it again"

without="$(managed "$WORK/empty")"
grep -E "co.kirkconsulting.colima|load-colima" <<<"$without" && fail "no colima, but its agent or loader is managed"
echo "PASS: without colima, no agent and no loader"
