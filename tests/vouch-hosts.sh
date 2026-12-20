#!/bin/bash
# vouch (the CLI pin, VOUCH_URL and the vouch-access skill) is opt-in by hostname in
# .chezmoidata.yaml (vouch.hosts): a listed host gets all of it, no other machine any.
#
#   ./tests/vouch-hosts.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
cz() { # cz <os> <hostname> <chezmoi args>
    local os="$1" host="$2"
    shift 2
    mkdir -p "$WORK/$host"
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/$host.boltdb" \
        --destination "$WORK/$host" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}}" "$@" </dev/null
}
targets=(.config/mise/conf.d/vouch.toml .agents/skills/vouch-access .claude/skills/vouch-access)

hosts="$(cz linux none execute-template '{{ .vouch.hosts | join " " }}')"
[ -n "$hosts" ] || fail "no vouch.hosts in .chezmoidata.yaml"
for h in $hosts; do
    m="$(cz linux "$h" managed --include dirs,files,symlinks)"
    for t in "${targets[@]}"; do grep -qx "$t" <<<"$m" || fail "$h doesn't get $t"; done
    abs=()
    for t in "${targets[@]}"; do abs+=("$WORK/$h/$t"); mkdir -p "$(dirname "$WORK/$h/$t")"; done
    cz linux "$h" apply "${abs[@]}"
    cz linux "$h" apply "${abs[@]}"
    [ -z "$(cz linux "$h" status "${abs[@]}")" ] || fail "$h: applying again would still change vouch files"
    cmp -s "$WORK/$h/.claude/skills/vouch-access/SKILL.md" "$HERE/dot_agents/skills/vouch-access/SKILL.md" ||
        fail "$h: Claude's vouch-access link doesn't resolve to the skill"
done
for machine in "darwin tkol" "linux some-box"; do
    # shellcheck disable=SC2086 # two words: os hostname
    m="$(cz $machine managed --include dirs,files,symlinks)"
    for t in "${targets[@]}"; do
        if grep -qx "$t" <<<"$m"; then fail "$machine gets $t"; fi
    done
done
echo "PASS: vouch reaches only its listed hosts, applies idempotently and links its skill for Claude"
