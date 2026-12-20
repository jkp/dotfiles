#!/bin/bash
# Machine-specific config is opt-in by hostname in .chezmoidata.yaml (jobs,
# scratch, vouch). Whatever tkol gets only because it is listed there must reach no
# other machine: not Linux, not an unlisted Mac.
#
#   ./tests/host-gating.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
# Targets chezmoi would manage for <os> <hostname> [extra data].
managed() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}${3:-}}" \
        managed --include files,scripts,symlinks --exclude encrypted </dev/null | sort
}

# What tkol gets from its host lists: everything that goes when they're emptied.
gated="$(comm -23 <(managed darwin tkol) <(managed darwin tkol ',"jobs":{"tkol":[]},"scratch":{"tkol":[]},"tailscaleKillSwitch":{"hosts":[]}'))"
for anchor in Library/LaunchAgents/co.kirkconsulting.pitchfork.plist .config/pitchfork-jobs/config.toml .local/bin/scratch-volume .local/bin/tart-runners .tart .colima .config/tailscale/kill-switch.mobileconfig tailscale-kill-switch.sh; do
    grep -qx "$anchor" <<<"$gated" || fail "tkol's host lists don't bring $anchor: $gated"
done

for machine in "linux tkol" "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    leaked="$(comm -12 <(managed $machine) <(printf '%s\n' "$gated"))"
    [ -z "$leaked" ] || fail "$machine gets tkol-only config: $leaked"
done

grep -q '^pitchfork' "$HERE/dot_config/mise/config.toml" && fail "pitchfork is pinned for every machine"

# vouch.hosts: what a listed agent host gets only because it is listed reaches no other machine.
for h in $(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ .vouch.hosts | join " " }}' </dev/null); do
    vouch="$(comm -23 <(managed linux "$h") <(managed linux "$h" ',"vouch":{"hosts":[]}'))"
    for anchor in .config/mise/conf.d/vouch.toml .agents/skills/vouch-access/SKILL.md .claude/skills/vouch-access; do
        grep -qx "$anchor" <<<"$vouch" || fail "$h's vouch.hosts entry doesn't bring $anchor: $vouch"
    done
    for machine in "darwin tkol" "linux some-box"; do
        # shellcheck disable=SC2086 # two words: os hostname
        leaked="$(comm -12 <(managed $machine) <(printf '%s\n' "$vouch"))"
        [ -z "$leaked" ] || fail "$machine gets vouch-only config: $leaked"
    done
done

if managed darwin tkol | grep -Fx 'enable-tart-runners-softnet.sh' >/dev/null; then
    fail "chezmoi still manages Softnet privilege setup"
fi

echo "PASS: tkol-only and vouch-only config reach no other machine"
