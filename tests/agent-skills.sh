#!/bin/bash
# Personal agent skills and plugins: skills are portable and Claude-linked; the
# modify_ templates add plugin entries without disturbing app-written config.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
printf '[data]\nfixture = true\n' > "$WORK/none.toml"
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

# Copied verbatim: the bootstrap test skips skill-only changes, so no skill file
# may carry a chezmoi attribute (template, script, prefix) that apply would act on.
if (cd "$skills" && find . -mindepth 1 | grep -E '/(dot_|private_|executable_|exact_|encrypted_|readonly_|empty_|literal_|create_|modify_|remove_|run_|symlink_|external_|once_|onchange_|\.chezmoi)|\.(tmpl|literal|age|asc)$'); then
    fail "chezmoi attribute in a skill path"
fi

# Portable and publishable: no home paths, no project mappings in the skills.
if grep -rnE '/Users/|/home/' "$skills"; then fail "home path in a skill"; fi
[[ ! -d "$skills/personal-beads/references" ]] || fail "project mappings belong in tracker workspaces"
grep -q 'TRACKER.md' "$skills/personal-beads/SKILL.md" || fail "personal-beads must discover TRACKER.md"

# One personal instructions file for both agents. Codex doesn't expand @imports,
# so it must be self-contained, and any ~/.agents file it points at must exist.
agents_tmpl="$HERE/dot_agents/AGENTS.md.tmpl"
[[ -f "$agents_tmpl" ]] || fail "no dot_agents/AGENTS.md.tmpl"
[[ ! -e "$HERE/dot_agents/AGENTS.md" ]] || fail "plain dot_agents/AGENTS.md should be AGENTS.md.tmpl"
[[ "$(cat "$HERE/dot_claude/symlink_CLAUDE.md" 2>/dev/null)" == "../.agents/AGENTS.md" ]] || fail "~/.claude/CLAUDE.md must link to AGENTS.md"
[[ "$(cat "$HERE/dot_codex/symlink_AGENTS.md" 2>/dev/null)" == "../.agents/AGENTS.md" ]] || fail "~/.codex/AGENTS.md must link to AGENTS.md"
render_agents_for() { # render_agents_for <os> <hostname>
    chezmoi --source "$HERE" --config "$WORK/none.toml" --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" \
        cat "$WORK/home/.agents/AGENTS.md" </dev/null
}
render_agents_for darwin tkol > "$WORK/AGENTS-nicely.md"
render_agents_for linux some-box > "$WORK/AGENTS-default.md"
for rendered in "$WORK/AGENTS-nicely.md" "$WORK/AGENTS-default.md"; do
    if grep -nE '(^|[[:space:]])@[~./a-zA-Z]' "$rendered"; then fail "$(basename "$rendered") uses @imports Codex can't read"; fi
    grep -q 'personal-beads/SKILL.md' "$rendered" || fail "$(basename "$rendered") lost the personal-beads pointer"
    for p in $(grep -oE '~/\.agents/[A-Za-z0-9_./-]+[A-Za-z0-9_]' "$rendered"); do
        [[ -e "$HERE/dot_agents/${p#\~/.agents/}" ]] || fail "$(basename "$rendered") points at missing $p"
    done
    # Agent shells don't activate mise's env, so NICELY is unset there even on nicely hosts.
    if grep -q 'NICELY=1' "$rendered"; then fail "$(basename "$rendered") keys the nicely rule on NICELY=1, which agent shells never see"; fi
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
grep -q '## Be nice on shared machines' "$WORK/AGENTS-nicely.md" || fail "opted-in AGENTS.md must include canonical nicely guidance"
grep -q 'configuring-tasks' "$WORK/AGENTS-nicely.md" || fail "opted-in AGENTS.md must point to configuring-tasks"
grep -q 'command -v nicely.*configuring-tasks' "$WORK/AGENTS-default.md" || fail "control AGENTS.md must preserve prior nicely blurb"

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

echo "PASS: skills portable and Claude-linked; plugin config merges idempotently"
