#!/bin/bash
# Personal agent skills and plugins: skills are portable and Claude-linked; the
# modify_ templates add plugin entries without disturbing app-written config.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
printf '[data]\nfixture = true\n[warnings]\nconfigFileTemplateHasChanged = false\n' > "$WORK/none.toml"
render() { # render <template-file> < input
    chezmoi --source "$HERE" --config "$WORK/none.toml" execute-template --with-stdin "$(cat "$1")"
}

skills="$HERE/dot_agents/skills"
links="$HERE/dot_claude/skills"
[[ -d "$skills" ]] || fail "no dot_agents/skills"

# Every personal skill is linked for Claude, and every link has a skill.
for d in "$skills"/*/; do
    n="$(basename "$d")"
    [[ -f "$d/SKILL.md" ]] || fail "$n has no SKILL.md"
    [[ "$(cat "$links/symlink_$n" 2>/dev/null)" == "../../.agents/skills/$n" ]] \
        || fail "$n is not linked into ~/.claude/skills"
done
for l in "$links"/symlink_*; do
    [[ -d "$skills/$(basename "$l" | sed 's/^symlink_//')" ]] || fail "dangling Claude link $l"
done

# Skill contents are copied verbatim: no chezmoi attribute in a skill path.
skill_paths="$(cd "$skills" && find . -mindepth 1)"
if grep -E '/(dot_|private_|executable_|exact_|encrypted_|readonly_|empty_|literal_|create_|modify_|remove_|run_|symlink_|external_|once_|onchange_|\.chezmoi)|\.(tmpl|literal|age|asc)$' <<<"$skill_paths"; then
    fail "unexpected chezmoi attribute in a skill path"
fi
# The coordinator skill's ceiling (coord v2 design 10.2): raise it only with Jamie's approval.
lines=$(( $(wc -l <"$skills/personal-coordinator/SKILL.md") ))
(( lines <= 200 )) || fail "personal-coordinator/SKILL.md is $lines lines, over its 200-line ceiling"

# Portable and publishable: no home paths, no project mappings in the skills.
if grep -rnE '/Users/|/home/' "$skills"; then fail "home path in a skill"; fi
[[ ! -d "$skills/personal-beads/references" ]] || fail "project mappings belong in tracker workspaces"
grep -q 'TRACKER.md' "$skills/personal-beads/SKILL.md" || fail "personal-beads must discover TRACKER.md"

# One personal instructions file for both agents. Codex doesn't expand @imports,
# so it must be self-contained, and any ~/.agents file it points at must exist.
agents_md="$HERE/dot_agents/AGENTS.md"
[[ -f "$agents_md" ]] || fail "no dot_agents/AGENTS.md"
[[ "$(cat "$HERE/dot_claude/symlink_CLAUDE.md" 2>/dev/null)" == "../.agents/AGENTS.md" ]] || fail "~/.claude/CLAUDE.md must link to AGENTS.md"
[[ "$(cat "$HERE/dot_codex/symlink_AGENTS.md" 2>/dev/null)" == "../.agents/AGENTS.md" ]] || fail "~/.codex/AGENTS.md must link to AGENTS.md"
if grep -nE '(^|[[:space:]])@[~./a-zA-Z]' "$agents_md"; then fail "AGENTS.md uses @imports Codex can't read"; fi
grep -q 'personal-coordinator/SKILL.md' "$agents_md" || fail "AGENTS.md lost the personal-coordinator pointer"
grep -q 'jamie-merge-gate/rules.md' "$agents_md" || fail "AGENTS.md lost the jamie-merge-gate rules pointer"
for p in $(grep -oE '~/\.agents/[A-Za-z0-9_./-]+[A-Za-z0-9_]' "$agents_md"); do
    [[ -e "$HERE/dot_agents/${p#\~/.agents/}" ]] || fail "AGENTS.md points at missing $p"
done

# Antigravity parity on coord hosts: AGENTS.md and the 5 coord skills are managed and resolve.
agy_src="$HERE/dot_t3/private_userdata/private_providers/private_antigravity/private_ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config"
agy_dst=".t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config"
coord_skills=(personal-coordinator jamie-merge-gate wf wf-triage recap)
for s in "${coord_skills[@]}"; do
    [[ "$(cat "$agy_src/skills/symlink_$s" 2>/dev/null)" == "../../../../../../../.agents/skills/$s" ]] \
        || fail "Antigravity symlink for $s is missing or wrong"
done
coord_hosts="$(sed -n '/^coord:/,/^[^ ]/{/^  hosts:/,/^  [^ ]/s/^    \([A-Za-z0-9.-]*\):.*/\1/p;}' "$HERE/.chezmoidata.yaml")"
[[ -n "$coord_hosts" ]] || fail "no coord.hosts in .chezmoidata.yaml"
mkdir -p "$WORK/agy-home"
agy_managed() {
    chezmoi --source "$HERE" --config "$WORK/none.toml" --persistent-state "$WORK/agy-state.boltdb" \
        --destination "$WORK/agy-home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}${3:-}}" \
        managed --include dirs,files,symlinks --exclude encrypted </dev/null
}
for h in $coord_hosts; do
    m="$(agy_managed linux "$h")"
    grep -Fxq "$agy_dst/AGENTS.md" <<<"$m" || fail "coord host $h misses Antigravity AGENTS.md"
    for s in "${coord_skills[@]}"; do
        grep -Fxq "$agy_dst/skills/$s" <<<"$m" || fail "coord host $h misses Antigravity skill $s"
    done
done
# Non-coord hosts (neither, or nicely-only) must not get the coord skills.
for machine in "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    m="$(agy_managed $machine)"
    if grep -Fxq "$agy_dst/AGENTS.md" <<<"$m"; then fail "$machine gets Antigravity AGENTS.md"; fi
    for s in "${coord_skills[@]}"; do
        if grep -Fxq "$agy_dst/skills/$s" <<<"$m"; then fail "$machine gets Antigravity coord skill $s"; fi
    done
done
m_nicely_only="$(agy_managed linux nicely-only ',"nicely":{"hosts":["nicely-only"]}')"
grep -Fxq "$agy_dst/AGENTS.md" <<<"$m_nicely_only" || fail "nicely-only host misses Antigravity AGENTS.md"
grep -Fxq "$agy_dst/skills/configuring-tasks" <<<"$m_nicely_only" || fail "nicely-only host misses configuring-tasks"
for s in "${coord_skills[@]}"; do
    if grep -Fxq "$agy_dst/skills/$s" <<<"$m_nicely_only"; then fail "nicely-only host gets Antigravity coord skill $s"; fi
done
# Apply into a temp home on a coord host and verify every Antigravity coord skill symlink resolves to SKILL.md.
mkdir -p "$WORK/agy-home/.agents/skills" "$WORK/agy-home/$agy_dst/skills"
apply_targets=("$WORK/agy-home/$agy_dst/AGENTS.md")
for s in "${coord_skills[@]}"; do
    apply_targets+=("$WORK/agy-home/.agents/skills/$s" "$WORK/agy-home/$agy_dst/skills/$s")
done
chezmoi --source "$HERE" --config "$WORK/none.toml" --persistent-state "$WORK/agy-state.boltdb" \
    --destination "$WORK/agy-home" --no-tty \
    --override-data '{"chezmoi":{"os":"linux","hostname":"supertest-dev-01"}}' \
    apply "${apply_targets[@]}" </dev/null
for s in "${coord_skills[@]}"; do
    [[ -f "$WORK/agy-home/$agy_dst/skills/$s/SKILL.md" ]] \
        || fail "Antigravity skill symlink $s did not resolve to SKILL.md after apply"
done
for gone in .claude/instructions .claude/docs; do
    grep -qx "$gone" "$HERE/.chezmoiremove" || fail "$gone must be in .chezmoiremove"
done

# Third-party skills come from upstream for both agents.
installer="$HERE/run_onchange_after_install-agent-skills.sh.tmpl"
render "$installer" < /dev/null > "$WORK/install.sh"
bash -n "$WORK/install.sh"
for repo in t3dotgg/tstack vercel-labs/skills mwunsch/termscope mattpocock/skills DietrichGebert/ponytail; do
    grep -q "$repo" "$WORK/install.sh" || fail "installer misses $repo"
done
grep -q 'skills supertest-ai/nicely configuring-tasks' "$WORK/install.sh" || fail "installer misses nicely's configuring-tasks skill"
grep -q 'command -v nicely.*configuring-tasks' "$agents_md" || fail "AGENTS.md must send heavy commands through nicely where it is installed"
# Agent shells don't activate mise's env, so NICELY is unset there even on nicely hosts.
if grep -q 'NICELY=1' "$agents_md"; then fail "AGENTS.md keys the nicely rule on NICELY=1, which agent shells never see"; fi

# Claude settings: entries added, other keys kept, already-correct input untouched.
claude="$HERE/dot_claude/modify_private_settings.json"
render "$claude" < /dev/null > "$WORK/empty.json"
printf '{"model":"opus","enabledPlugins":{"x@y":false},"permissions":{"allow":["Bash(ls)"]}}' > "$WORK/in.json"
render "$claude" < "$WORK/in.json" > "$WORK/merged.json"
render "$claude" < "$WORK/merged.json" > "$WORK/again.json"
cmp -s "$WORK/merged.json" "$WORK/again.json" || fail "Claude settings modify is not idempotent"
python3 - "$WORK" <<'PY'
import json, pathlib, sys
w = pathlib.Path(sys.argv[1])
for name in ('empty.json', 'merged.json'):
    d = json.loads((w / name).read_text())
    assert d['enabledPlugins']['ponytail@ponytail'] is True, name
    assert d['extraKnownMarketplaces']['ponytail']['source'] == {'source': 'github', 'repo': 'DietrichGebert/ponytail'}, name
d = json.loads((w / 'merged.json').read_text())
assert d['model'] == 'opus' and d['permissions'] == {'allow': ['Bash(ls)']}
assert d['enabledPlugins']['x@y'] is False, 'must not touch other plugins'
for name in ('empty.json', 'merged.json'):
    denied = [e['serverName'] for e in json.loads((w / name).read_text())['deniedMcpServers']]
    assert len(denied) == len(set(denied)) == 32, name
    assert {'plugin:small-business:stripe', 'plugin:engineering:datadog', 'plugin:engineering:notion', 'plugin:small-business:shopify', 'plugin:small-business:slack', 'plugin:engineering:slack'} <= set(denied), name
    assert all(n.startswith(('plugin:small-business:', 'plugin:engineering:')) for n in denied), name
PY

# Codex config: tables appended once, existing text byte-for-byte preserved.
codex="$HERE/dot_codex/modify_private_config.toml"
render "$codex" < /dev/null > "$WORK/empty.toml"
[[ "$(head -c1 "$WORK/empty.toml")" == "[" ]] || fail "new Codex config starts with a blank line"
printf '# mine\nmodel = "gpt-5"\n\n[projects."/x"]\ntrust_level = "trusted"' > "$WORK/in.toml"
render "$codex" < "$WORK/in.toml" > "$WORK/merged.toml"
render "$codex" < "$WORK/merged.toml" > "$WORK/again.toml"
cmp -s "$WORK/merged.toml" "$WORK/again.toml" || fail "Codex config modify is not idempotent"
[[ "$(head -c "$(wc -c < "$WORK/in.toml")" "$WORK/merged.toml")" == "$(cat "$WORK/in.toml")" ]] \
    || fail "Codex config modify rewrote existing text"
printf '[plugins."ponytail@ponytail"]\nenabled = false\n' > "$WORK/off.toml"
render "$codex" < "$WORK/off.toml" > "$WORK/off-out.toml"
python3 - "$WORK" <<'PY'
import pathlib, sys, tomllib
w = pathlib.Path(sys.argv[1])
for name in ('empty.toml', 'merged.toml'):
    d = tomllib.loads((w / name).read_text())
    assert d['plugins']['ponytail@ponytail']['enabled'] is True, name
    assert d['marketplaces']['ponytail'] == {'source_type': 'git', 'source': 'https://github.com/DietrichGebert/ponytail.git'}, name
d = tomllib.loads((w / 'merged.toml').read_text())
assert d['model'] == 'gpt-5' and d['projects']['/x']['trust_level'] == 'trusted'
off = tomllib.loads((w / 'off-out.toml').read_text())
assert off['plugins']['ponytail@ponytail']['enabled'] is False, 'a deliberate disable must stick'
PY

# chezmoi must manage settings.json despite the .claude/*.json ignore, and keep
# both config files private (the apps write them 0600).
managed="$(chezmoi --source "$HERE" --config "$WORK/none.toml" managed --path-style source-relative)"
grep -qx 'dot_claude/modify_private_settings.json' <<<"$managed" || fail "Claude settings.json not managed as private"
grep -qx 'dot_codex/modify_private_config.toml' <<<"$managed" || fail "Codex config.toml not managed as private"

echo "PASS: skills portable and Claude-linked (personal-coordinator/SKILL.md: $lines/200 lines); plugin config merges idempotently"
