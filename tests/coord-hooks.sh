#!/bin/bash
# coord (jkp/coord) ships through chezmoi: the binary pin, its config, and the hook
# entries in Claude's settings.json and Codex's config.toml (with their trust).
# Renders only into a temp destination; never touches the real home.
#
#   ./tests/coord-hooks.sh                 # render, merge, kill-switch and gating tests
#   COORD_BIN=/path/to/coord ./tests/coord-hooks.sh   # plus the e2e through a real coord
# The Codex trust check runs when `codex` and `node` are installed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(cd "$(mktemp -d)" && pwd -P)" # physical path: Codex keys trust by it
trap 'rm -rf "$WORK"' EXIT
FIX="$HERE/tests/fixtures/coord"
fail() { echo "FAIL: $*" >&2; exit 1; }

printf '[data]\nfixture = true\n' >"$WORK/none.toml"
DEST="$WORK/home"
mkdir -p "$DEST"
cz() { chezmoi --source "$HERE" --config "$WORK/none.toml" --persistent-state "$WORK/state.boltdb" \
    --destination "$DEST" --no-tty "$@"; }

# Data for a host: on (listed in coord.hosts) or off; $2 sets onFailureBlock.
data() {
    local hosts='{}'
    [[ "$1" == on ]] && hosts='{"testhost":"~/coord-beads"}'
    printf '{"chezmoi":{"hostname":"testhost","os":"darwin"},"coord":{"hosts":%s,"onFailureBlock":%s}}' \
        "$hosts" "${2:-false}"
}
render() { # render <on|off> <template> [onFailureBlock] < input
    cz --override-data "$(data "$1" "${3:-false}")" execute-template --with-stdin "$(cat "$2")"
}
claude="$HERE/dot_claude/modify_private_settings.json"
codex="$HERE/dot_codex/modify_private_config.toml"
agy_rel=".t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config/hooks.json"
antigravity="$HERE/dot_t3/private_userdata/private_providers/private_antigravity/private_ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config/modify_private_hooks.json"

# --- Claude settings.json -----------------------------------------------------
render on "$claude" </dev/null >"$WORK/c-empty.json"
render on "$claude" <"$FIX/claude-settings.json" >"$WORK/c-live.json"
render on "$claude" <"$WORK/c-live.json" >"$WORK/c-again.json"
cmp -s "$WORK/c-live.json" "$WORK/c-again.json" || fail "Claude coord hooks don't re-render idempotently"
render off "$claude" <"$WORK/c-live.json" >"$WORK/c-off.json"
render off "$claude" </dev/null >"$WORK/c-off-empty.json"
render on "$claude" <"$FIX/claude-settings.json" true >"$WORK/c-block.json"
# Stale coord entries (an older command, a handler sharing a group with a foreign one)
# are replaced, never duplicated, and the foreign handler stays.
python3 - "$FIX/claude-settings.json" "$WORK/c-stale-in.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['hooks']['PostToolUse'] = [{'matcher': 'old', 'hooks': [{'type': 'command', 'command': 'coord hook PostToolUse', 'timeout': 9}]}]
d['hooks']['UserPromptSubmit'][0]['hooks'].append({'type': 'command', 'command': 'coord hook UserPromptSubmit'})
json.dump(d, open(sys.argv[2], 'w'))
PY
render on "$claude" <"$WORK/c-stale-in.json" >"$WORK/c-stale.json"
# A host that applied the first wiring (release matchers, UserPromptSubmit; claude-settings-v1.json)
# gets exactly what a fresh apply gives.
render on "$claude" <"$FIX/claude-settings-v1.json" >"$WORK/c-v1.json"
cmp -s "$WORK/c-live.json" "$WORK/c-v1.json" || fail "applying over the first Claude wiring left it behind: $(diff "$WORK/c-live.json" "$WORK/c-v1.json")"
# Nor does the second (2d39898: an AskUserQuestion hook; claude-settings-v2.json).
render on "$claude" <"$FIX/claude-settings-v2.json" >"$WORK/c-v2.json"
cmp -s "$WORK/c-live.json" "$WORK/c-v2.json" || fail "applying over the AskUserQuestion wiring left it behind: $(diff "$WORK/c-live.json" "$WORK/c-v2.json")"

python3 - "$WORK" "$FIX" <<'PY'
import json, pathlib, sys
w, fix = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
load = lambda n: json.loads((w / n).read_text())
DELEGATE = 'mcp__t3-code__(delegate_task|t3_thread_launch)'
# coord does no admission and holds no questions: only delegate and launch, before and after.
want = {
    'PreToolUse': [(DELEGATE, 'PreToolUse')],
    'PostToolUse': [(DELEGATE, 'PostToolUse')],
}
def coord_groups(d):
    out = {}
    for ev, groups in d.get('hooks', {}).items():
        for g in groups:
            for h in g['hooks']:
                if 'coord hook ' in h['command']:
                    out.setdefault(ev, []).append((g.get('matcher'), h))
    return out
def check_on(name, block=False):
    got = coord_groups(load(name))
    assert set(got) == set(want), (name, got)
    for ev, entries in want.items():
        assert len(got[ev]) == len(entries), (name, ev, got[ev])
        for (matcher, h), (wm, event) in zip(got[ev], entries):
            assert matcher == wm, (name, ev, matcher)
            assert h['command'] == f'if [ -e "$HOME/.config/coord/hooks-off" ] || [ "${{COORD_HOOKS_OFF:-}}" = 1 ]; then exec cat >/dev/null; fi; exec coord hook {event}', h
            assert h['type'] == 'command' and h['timeout'] == 5, h
            blocks = block and ev == 'PreToolUse'
            assert ('onFailure' in h) == blocks, (name, h)
            if blocks:
                assert h['onFailure'] == 'block', h
def foreign(d):
    return {ev: [g for g in gs if not any('coord hook ' in h['command'] for h in g['hooks'])]
            for ev, gs in d.get('hooks', {}).items()}
live_in = json.loads((fix / 'claude-settings.json').read_text())
for name in ('c-empty.json', 'c-live.json', 'c-stale.json'):
    check_on(name)
check_on('c-block.json', block=True)
# Foreign hooks and other keys exactly as they were.
live = load('c-live.json')
assert {k: v for k, v in foreign(live).items() if v} == live_in['hooks'], foreign(live)
assert live['model'] == 'opus' and live['enabledPlugins']['ponytail@ponytail'] is True
# Off: coord entries gone, foreign ones kept, no empty event lists left behind.
off = load('c-off.json')
assert coord_groups(off) == {}, off['hooks']
assert off['hooks'] == live_in['hooks'], off['hooks']
assert 'hooks' not in load('c-off-empty.json')
# A stale coord handler sharing a group loses only itself.
stale = load('c-stale.json')
ups = [g for g in stale['hooks']['UserPromptSubmit'] if any('muxy' in h['command'] for h in g['hooks'])]
assert len(ups) == 1 and len(ups[0]['hooks']) == 1, ups
PY

# --- Codex config.toml --------------------------------------------------------
codex_toml="$DEST/.codex/config.toml"
render on "$codex" </dev/null >"$WORK/x-empty.toml"
[[ "$(head -c1 "$WORK/x-empty.toml")" == "[" ]] || fail "new Codex config starts with a blank line"
render on "$codex" <"$FIX/codex-config.toml" >"$WORK/x-live.toml"
render on "$codex" <"$WORK/x-live.toml" >"$WORK/x-again.toml"
cmp -s "$WORK/x-live.toml" "$WORK/x-again.toml" || fail "Codex coord hooks don't re-render idempotently"
[[ "$(head -c "$(wc -c <"$FIX/codex-config.toml")" "$WORK/x-live.toml")" == "$(cat "$FIX/codex-config.toml")" ]] \
    || fail "Codex config modify rewrote existing text"
# Text Codex writes after the block stays put, and the block is replaced in place.
{ cat "$WORK/x-live.toml"; printf '\n[projects."/later"]\ntrust_level = "trusted"\n'; } >"$WORK/x-later-in.toml"
render on "$codex" <"$WORK/x-later-in.toml" >"$WORK/x-later.toml"
cmp -s "$WORK/x-later-in.toml" "$WORK/x-later.toml" || fail "Codex block not replaced in place"
render on "$codex" <"$FIX/codex-config.toml" true >"$WORK/x-block.toml"
render off "$codex" <"$WORK/x-later-in.toml" >"$WORK/x-off.toml"
# A coord entry outside the managed block (markers lost) fails the apply rather than duplicating trust keys.
sed '/^# >>> coord hooks/d' "$WORK/x-live.toml" >"$WORK/x-lost.toml"
if render on "$codex" <"$WORK/x-lost.toml" >/dev/null 2>"$WORK/x-lost.err"; then
    fail "Codex modify accepted coord entries outside its block"
fi
grep -q 'outside the managed block' "$WORK/x-lost.err" || fail "unclear error for lost markers: $(cat "$WORK/x-lost.err")"
# A host that applied the first wiring (codex-config-v1.toml: release matchers, a UserPromptSubmit group
# and its trust table) gets exactly what a fresh apply gives, and host off still gives back the original.
sed "s|/Users/me/.codex/config.toml|$codex_toml|" "$FIX/codex-config-v1.toml" >"$WORK/x-v1-in.toml"
grep -q "$codex_toml:user_prompt_submit:0:0" "$WORK/x-v1-in.toml" || fail "codex-config-v1.toml lost its UserPromptSubmit trust"
render on "$codex" <"$WORK/x-v1-in.toml" >"$WORK/x-v1.toml"
cmp -s "$WORK/x-live.toml" "$WORK/x-v1.toml" || fail "applying over the first Codex wiring left it behind: $(diff "$WORK/x-live.toml" "$WORK/x-v1.toml")"
render off "$codex" <"$WORK/x-v1-in.toml" >"$WORK/x-v1-off.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-v1-off.toml" || fail "host off left the first Codex wiring behind: $(diff "$FIX/codex-config.toml" "$WORK/x-v1-off.toml")"

python3 - "$WORK" "$codex_toml" <<'PY'
import hashlib, json, pathlib, sys, tomllib
w, cfg = pathlib.Path(sys.argv[1]), sys.argv[2]
load = lambda n: tomllib.loads((w / n).read_text())
MATCHER = 'mcp__t3_code[a-z_]*__(delegate_task|t3_thread_launch)'
want = [('PreToolUse', 'pre_tool_use', MATCHER), ('PostToolUse', 'post_tool_use', MATCHER)]
# Codex's trust identity (codex-rs hooks/src/engine/discovery.rs hook_hash + config fingerprint.rs):
# sha256 of the sorted, compact JSON of the event label, the matcher and the normalized handler.
def codex_hash(label, matcher, handler):
    ident = {'event_name': label, 'hooks': [{'async': False, **handler}]}
    if matcher is not None:
        ident['matcher'] = matcher
    return 'sha256:' + hashlib.sha256(json.dumps(ident, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
def check_on(name, block=False):
    d = load(name)
    for event, label, matcher in want:
        groups = d['hooks'][event]
        assert len(groups) == 1, (name, event, groups)
        g = groups[0]
        assert g.get('matcher') == matcher, (name, g)
        [h] = g['hooks']
        assert h['command'] == f'if [ -e "$HOME/.config/coord/hooks-off" ] || [ "${{COORD_HOOKS_OFF:-}}" = 1 ]; then exec cat >/dev/null; fi; exec coord hook {event}', h
        assert h['type'] == 'command' and h['timeout'] == 5, h
        assert ('onFailure' in h) == (block and event == 'PreToolUse'), (name, h)
        key = f'{cfg}:{label}:0:0'
        assert d['hooks']['state'][key]['trusted_hash'] == codex_hash(label, matcher, h), (name, key)
    assert 'UserPromptSubmit' not in d['hooks'], (name, d['hooks']['UserPromptSubmit'])
    assert f'{cfg}:user_prompt_submit:0:0' not in d['hooks']['state'], name
for name in ('x-empty.toml', 'x-live.toml', 'x-later.toml', 'x-v1.toml'):
    check_on(name)
check_on('x-block.toml', block=True)
live = load('x-live.toml')
assert live['hooks']['state']['/Users/me/.codex/hooks.json:stop:0:0']['trusted_hash'].startswith('sha256:576e9604')
assert live['features']['hooks'] is True and live['plugins']['ponytail@ponytail']['enabled'] is True
off = load('x-off.toml')
assert not any(k in off.get('hooks', {}) for k, _, _ in want), off['hooks']
assert not any(k.startswith(cfg) for k in off['hooks']['state']), off['hooks']['state']
assert off['projects']['/later']['trust_level'] == 'trusted'
assert 'coord hook' not in (w / 'x-off.toml').read_text()
PY

# Codex rewrites [hooks.state] itself (/hooks trust, config/batchWrite): it regroups every
# trust table where [hooks.state] first appears, or adds one after the last. coord's entries
# are kept by exact key wherever they land, and other tools' trust is never touched.
# Jamie's own inline Codex hook, with a comment: never coord's to touch.
cat >"$WORK/mine.toml" <<'EOF'

# my own hook
[[hooks.PreToolUse]]
matcher = "Bash"

[[hooks.PreToolUse.hooks]]
type = "command"
command = "echo mine"
timeout = 5

[[hooks.UserPromptSubmit]]

[[hooks.UserPromptSubmit.hooks]]
type = "command"
command = "echo mine too"
EOF
python3 - "$WORK/x-live.toml" "$WORK" "$codex_toml" "$WORK/mine.toml" "$WORK/x-v1-in.toml" <<'PY'
import pathlib, re, sys
src, w, cfg = pathlib.Path(sys.argv[1]).read_text(), pathlib.Path(sys.argv[2]), sys.argv[3]
MINE = open(sys.argv[4]).read()
trust = lambda text: re.findall(r'\n(\[hooks\.state\."' + re.escape(cfg) + r':[a-z_]+:0:0"\]\ntrusted_hash = "[^"]*"\n)', text)
foreign = '[hooks.state."/x/hooks.json:stop:1:0"]\ntrusted_hash = "sha256:aaaa"\n'
def regroup(text, n):
    coord = trust(text)
    assert len(coord) == n, coord
    for t in coord:
        text = text.replace('\n' + t, '', 1)
    return text.replace('[hooks.state]\n\n', '[hooks.state]\n\n' + '\n'.join(coord + [foreign]) + '\n', 1)
coord = trust(src)
regrouped = regroup(src, 2)
(w / 'x-regrouped.toml').write_text(regrouped)
# The first wiring, after Codex regrouped its three trust tables, with Jamie's hooks after the block.
(w / 'x-v1-mine.toml').write_text(regroup(pathlib.Path(sys.argv[5]).read_text(), 3) + MINE)
# Once coord's UserPromptSubmit group is gone, Jamie's own one is that event's first inline group, so its
# trust key is the one coord's used to be. Jamie's trust (a different hash) is his: it stays.
(w / 'x-mytrust.toml').write_text(src + MINE + f'\n[hooks.state."{cfg}:user_prompt_submit:0:0"]\ntrusted_hash = "sha256:bbbb"\n')
(w / 'x-added.toml').write_text(src + '\n' + foreign)
disabled = src.replace(coord[0], coord[0] + 'enabled = false\n')
(w / 'x-disabled.toml').write_text(disabled)
# Codex's path-form write adds a table after the last [hooks.state] one, which can be right
# after coord's hook definitions: it isn't coord's, so it stays.
after = src.replace('\n' + coord[0], '\n' + foreign + '\n' + coord[0], 1)
(w / 'x-after.toml').write_text(after)
# Once Codex regroups the trust tables, coord's block is the end of the file, so Jamie's own
# inline hook and comment land right after it. They aren't coord's, so they stay.
(w / 'x-mine.toml').write_text(regrouped + MINE)
# The same hook above coord's would take coord's trust key (Codex keys trust by position).
(w / 'x-before.toml').write_text(src.replace('# >>> coord hooks', MINE.lstrip('\n') + '\n# >>> coord hooks', 1))
PY
for case in regrouped added disabled after mine v1-mine mytrust; do
    render on "$codex" <"$WORK/x-$case.toml" >"$WORK/x-$case-out.toml"
    render on "$codex" <"$WORK/x-$case-out.toml" >"$WORK/x-$case-again.toml"
    cmp -s "$WORK/x-$case-out.toml" "$WORK/x-$case-again.toml" || fail "Codex render after a $case trust write isn't idempotent"
done
cmp -s "$WORK/x-regrouped.toml" "$WORK/x-regrouped-out.toml" || fail "re-render moved coord trust Codex had regrouped"
cmp -s "$WORK/x-added.toml" "$WORK/x-added-out.toml" || fail "re-render changed a file with a trust entry Codex added"
cmp -s "$WORK/x-after.toml" "$WORK/x-after-out.toml" || fail "re-render changed a file with a trust entry right after coord's block"
cmp -s "$WORK/x-mytrust.toml" "$WORK/x-mytrust-out.toml" || fail "re-render deleted Jamie's own UserPromptSubmit trust: $(diff "$WORK/x-mytrust.toml" "$WORK/x-mytrust-out.toml")"
cmp -s "$WORK/x-mine.toml" "$WORK/x-mine-out.toml" || fail "re-render changed Jamie's inline hook after coord's block: $(diff "$WORK/x-mine.toml" "$WORK/x-mine-out.toml")"
render off "$codex" <"$WORK/x-mine.toml" >"$WORK/x-mine-off.toml"
grep -q '^# my own hook$' "$WORK/x-mine-off.toml" && grep -q 'echo mine too' "$WORK/x-mine-off.toml" \
    || fail "host off deleted Jamie's inline hook or comment"
# An unlisted host with Jamie's own inline hooks: their trust takes coord's keys, and isn't coord's to delete.
{ cat "$FIX/codex-config.toml" "$WORK/mine.toml"
  printf '\n[hooks.state."%s:pre_tool_use:0:0"]\ntrusted_hash = "sha256:cccc"\n' "$codex_toml"
  printf '\n[hooks.state."%s:post_tool_use:0:0"]\ntrusted_hash = "sha256:dddd"\n' "$codex_toml"; } >"$WORK/x-unlisted.toml"
render off "$codex" <"$WORK/x-unlisted.toml" >"$WORK/x-unlisted-out.toml"
cmp -s "$WORK/x-unlisted.toml" "$WORK/x-unlisted-out.toml" \
    || fail "host off deleted Jamie's own trust at coord's keys: $(diff "$WORK/x-unlisted.toml" "$WORK/x-unlisted-out.toml")"
if render on "$codex" <"$WORK/x-before.toml" >/dev/null 2>"$WORK/x-before.err"; then
    fail "a foreign inline hook before coord's block would silently take coord's trust key"
fi
grep -q "before coord's" "$WORK/x-before.err" || fail "unclear error for a foreign inline hook before coord's: $(cat "$WORK/x-before.err")"
# Host on, then off: byte for byte the file it started as.
render off "$codex" <"$WORK/x-live.toml" >"$WORK/x-roundtrip.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-roundtrip.toml" || fail "Codex config on then off isn't a byte-for-byte round trip: $(diff "$FIX/codex-config.toml" "$WORK/x-roundtrip.toml")"
render off "$codex" <"$WORK/x-regrouped-out.toml" >"$WORK/x-regrouped-off.toml"
python3 - "$WORK" "$codex_toml" <<'PY'
import pathlib, sys, tomllib
w, cfg = pathlib.Path(sys.argv[1]), sys.argv[2]
for case in ('regrouped', 'added', 'disabled', 'after', 'mine', 'v1-mine'):
    d = tomllib.loads((w / f'x-{case}-out.toml').read_text())
    state = d['hooks']['state']
    assert state['/Users/me/.codex/hooks.json:stop:0:0']['trusted_hash'].startswith('sha256:576e9604'), case
    if case != 'disabled':
        assert state['/x/hooks.json:stop:1:0'] == {'trusted_hash': 'sha256:aaaa'}, case
    for label in ('pre_tool_use', 'post_tool_use'):
        assert state[f'{cfg}:{label}:0:0']['trusted_hash'].startswith('sha256:'), (case, label)
    assert f'{cfg}:user_prompt_submit:0:0' not in state, case
    assert 'coord hook UserPromptSubmit' not in (w / f'x-{case}-out.toml').read_text(), case
# The first wiring's leftovers go, and Jamie's own hooks after the block stay, in order.
v1 = tomllib.loads((w / 'x-v1-mine-out.toml').read_text())['hooks']
assert [g['hooks'][0]['command'] for g in v1['PreToolUse'][1:] + v1['UserPromptSubmit']] == ['echo mine', 'echo mine too'], v1
assert v1 == tomllib.loads((w / 'x-mine-out.toml').read_text())['hooks'], 'v1 migration differs from a fresh apply'

d = tomllib.loads((w / 'x-disabled-out.toml').read_text())
assert d['hooks']['state'][f'{cfg}:pre_tool_use:0:0']['enabled'] is False, 'a deliberate disable must stick'
mine = tomllib.loads((w / 'x-mine-off.toml').read_text())['hooks']
assert [g['hooks'][0]['command'] for g in mine['PreToolUse'] + mine['UserPromptSubmit']] == ['echo mine', 'echo mine too'], mine
off = tomllib.loads((w / 'x-regrouped-off.toml').read_text())
assert off['hooks']['state']['/x/hooks.json:stop:1:0'] == {'trusted_hash': 'sha256:aaaa'}
assert not any(k.startswith(cfg) for k in off['hooks']['state']), off['hooks']['state']
PY

# --- Antigravity hooks.json ---------------------------------------------------
render on "$antigravity" </dev/null >"$WORK/a-empty.json"
render on "$antigravity" <"$FIX/antigravity-hooks.json" >"$WORK/a-live.json"
render on "$antigravity" <"$WORK/a-live.json" >"$WORK/a-again.json"
cmp -s "$WORK/a-live.json" "$WORK/a-again.json" || fail "Antigravity coord hooks don't re-render idempotently"
render off "$antigravity" <"$WORK/a-live.json" >"$WORK/a-off.json"
render off "$antigravity" <"$WORK/a-empty.json" >"$WORK/a-off-only.json"
render off "$antigravity" </dev/null >"$WORK/a-off-empty.json"
[[ ! -s "$WORK/a-off-only.json" ]] || fail "host off on coord-only Antigravity hooks.json didn't empty it: $(cat "$WORK/a-off-only.json")"
[[ ! -s "$WORK/a-off-empty.json" ]] || fail "host off on empty Antigravity hooks.json didn't stay empty: $(cat "$WORK/a-off-empty.json")"
python3 - "$FIX/antigravity-hooks.json" "$WORK/a-stale-in.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['coord'] = {'PreToolUse': [{'matcher': 'old', 'hooks': [{'type': 'command', 'command': 'coord hook PreToolUse', 'timeout': 9}]}]}
json.dump(d, open(sys.argv[2], 'w'))
PY
render on "$antigravity" <"$WORK/a-stale-in.json" >"$WORK/a-stale.json"
cmp -s "$WORK/a-live.json" "$WORK/a-stale.json" || fail "stale Antigravity coord entry wasn't replaced cleanly"

python3 - "$WORK" "$FIX" <<'PY'
import json, pathlib, sys
w, fix = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
load = lambda n: json.loads((w / n).read_text())
MATCHER = 'mcp_t3-code_(delegate_task|t3_thread_launch|tool_call)'
live_in = json.loads((fix / 'antigravity-hooks.json').read_text())
for name in ('a-empty.json', 'a-live.json', 'a-stale.json'):
    d = load(name)
    coord = d['coord']
    assert set(coord) == {'PreToolUse', 'PostToolUse'}, (name, coord)
    for ev in ('PreToolUse', 'PostToolUse'):
        [g] = coord[ev]
        assert g['matcher'] == MATCHER, (name, ev, g)
        [h] = g['hooks']
        assert h['type'] == 'command' and h['timeout'] == 5, (name, ev, h)
        assert h['command'] == f'if [ -e "$HOME/.config/coord/hooks-off" ] || [ "${{COORD_HOOKS_OFF:-}}" = 1 ]; then exec cat >/dev/null; fi; exec coord hook {ev}', h
        assert 'onFailure' not in h, (name, ev, h)
live = load('a-live.json')
assert live['lint-checker'] == live_in['lint-checker'], live
off = load('a-off.json')
assert off == live_in, off
PY

# --- Kill switch, through the exact rendered command strings ----------------------
mkdir -p "$WORK/stub"
cat >"$WORK/stub/coord" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$WORK/stub.log"
cat >>"$WORK/stub.log"
EOF
chmod +x "$WORK/stub/coord"
python3 - "$WORK/c-live.json" "$WORK/x-live.toml" "$WORK/a-live.json" >"$WORK/commands" <<'PY'
import json, sys, tomllib
c = json.load(open(sys.argv[1]))['hooks']
x = tomllib.load(open(sys.argv[2], 'rb'))['hooks']
a = json.load(open(sys.argv[3]))['coord']
for harness, hooks in (('claude', c), ('codex', x), ('antigravity', a)):
    for ev in ('PreToolUse', 'PostToolUse'):
        for g in hooks[ev]:
            for h in g['hooks']:
                if 'coord hook ' in h['command']:
                    print(f"{harness}\t{ev}\t{h['command']}")
PY
[[ "$(wc -l <"$WORK/commands")" -eq 6 ]] || fail "expected 6 coord commands, got: $(cat "$WORK/commands")"
# Two switches: the marker file (instant, no restart) and the env var (set where T3 starts).
mkdir -p "$WORK/on-home" "$WORK/off-home/.config/coord"
touch "$WORK/off-home/.config/coord/hooks-off"
switched_off() { # switched_off <label> <command> <env...>: coord must not run, nothing printed, exit 0
    local label="$1" command="$2"; shift 2
    : >"$WORK/stub.log"
    out="$(env -u COORD_HOOKS_OFF PATH="$WORK/stub:$PATH" "$@" sh -c "$command" <<<'{"probe":1}')" \
        || fail "$label exits non-zero: $command"
    [[ -z "$out" && ! -s "$WORK/stub.log" ]] || fail "$label still ran coord: $command"
    # The harness writes the payload into a pipe: switched off, the hook still reads it all,
    # or a payload bigger than the pipe buffer gets the harness a broken pipe.
    head -c 1000000 /dev/zero | env -u COORD_HOOKS_OFF PATH="$WORK/stub:$PATH" "$@" sh -c "$command" \
        || fail "$label leaves the harness a broken pipe: $command"
}
while IFS=$'\t' read -r _ event command; do
    switched_off "COORD_HOOKS_OFF=1" "$command" HOME="$WORK/on-home" COORD_HOOKS_OFF=1
    switched_off "~/.config/coord/hooks-off" "$command" HOME="$WORK/off-home"
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/on-home" PATH="$WORK/stub:$PATH" sh -c "$command" <<<'{"probe":1}'
    [[ "$(cat "$WORK/stub.log")" == "hook $event"$'\n''{"probe":1}' ]] \
        || fail "$command didn't pass the event and payload: $(cat "$WORK/stub.log")"
done <"$WORK/commands"

# --- Matchers: which payloads reach coord at all -----------------------------------
# Every rendered command whose event and matcher fit a payload, as the harness picks them. Claude and
# Codex differ on anchoring, so each coord matcher must give the same answer either way.
dispatch() { # dispatch <claude|codex|antigravity> <payload> [tool_name]
    python3 - "$WORK/c-live.json" "$WORK/x-live.toml" "$WORK/a-live.json" "$@" <<'PY'
import json, re, sys, tomllib
c = json.load(open(sys.argv[1]))['hooks']
x = tomllib.load(open(sys.argv[2], 'rb'))['hooks']
a = json.load(open(sys.argv[3]))['coord']
p = json.load(open(sys.argv[5]))
event = p.get('hook_event_name') or p.get('hookEventName')
tool = sys.argv[6] if len(sys.argv) > 6 else (p.get('tool_name') or (p.get('toolCall') or {}).get('name', ''))
for g in {'claude': c, 'codex': x, 'antigravity': a}[sys.argv[4]].get(event, []):
    m = g.get('matcher')
    for h in g['hooks']:
        if 'coord hook ' not in h['command']:
            continue
        hit = m is None or bool(re.search(m, tool))
        assert m is None or hit == bool(re.fullmatch(m, tool)), (m, tool)
        if hit:
            print(h['command'])
PY
}
reaches() { # reaches <claude|codex|antigravity> <payload> [tool_name]: coord gets the event and the payload
    local cmds
    cmds="$(dispatch "$@")" || fail "dispatch failed: $*"
    [[ "$(wc -l <<<"$cmds")" -eq 1 && -n "$cmds" ]] || fail "$* should run exactly one coord command, got: $cmds"
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/on-home" PATH="$WORK/stub:$PATH" sh -c "$cmds" <"$2"
    [[ "$(head -1 "$WORK/stub.log")" == "hook $(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p.get("hook_event_name") or p["hookEventName"])' "$2")" ]] \
        && cmp -s <(tail -n +2 "$WORK/stub.log") "$2" || fail "$* didn't reach coord with its payload"
}
misses() { # misses <claude|codex> <payload> [tool_name]: no coord command runs
    local cmds
    cmds="$(dispatch "$@")" || fail "dispatch failed: $*"
    [[ -z "$cmds" ]] || fail "$* reached coord: $cmds"
}
printf '{"hook_event_name":"UserPromptSubmit","prompt":"hi"}' >"$WORK/prompt.json"
# Codex: T3's server is t3_code or t3_code_direct (the spike's 12/2 probe called mcp__t3_code_direct__*).
reaches codex "$FIX/codex-pre-delegate.json"
reaches codex "$FIX/codex-post-delegate.json"
for tool in mcp__t3_code__delegate_task mcp__t3_code__t3_thread_launch mcp__t3_code_direct__t3_thread_launch; do
    reaches codex "$FIX/codex-pre-delegate.json" "$tool"
    reaches codex "$FIX/codex-post-delegate.json" "$tool"
done
reaches claude "$FIX/claude-pre-delegate.json"
reaches claude "$FIX/claude-post-delegate.json"
reaches claude "$FIX/claude-pre-delegate.json" mcp__t3-code__t3_thread_launch
reaches claude "$FIX/claude-post-delegate.json" mcp__t3-code__t3_thread_launch
# coord does no admission: task results, other T3 tools, prompts and Bash never reach it.
for server in t3_code t3_code_direct; do
    for tool in task_status t3_thread_read task_cancel t3_thread_send t3_thread_wait t3_thread_list; do
        misses codex "$FIX/codex-post-delegate.json" "mcp__${server}__$tool"
        misses codex "$FIX/codex-pre-delegate.json" "mcp__${server}__$tool"
    done
done
for tool in task_status t3_thread_read task_cancel t3_thread_send t3_thread_wait; do
    misses claude "$FIX/claude-post-delegate.json" "mcp__t3-code__$tool"
    misses claude "$FIX/claude-pre-delegate.json" "mcp__t3-code__$tool"
done
for tool in mcp__t3_code__delegate_task mcp__t3_code_direct__t3_thread_launch Bash; do
    misses claude "$FIX/claude-post-delegate.json" "$tool"
done
misses codex "$FIX/codex-post-delegate.json" Bash
misses codex "$FIX/codex-pre-delegate.json" AskUserQuestion
misses claude "$FIX/claude-post-delegate.json" AskUserQuestion
misses claude "$FIX/claude-pre-delegate.json" AskUserQuestion
misses claude "$WORK/prompt.json"
misses codex "$WORK/prompt.json"
# Antigravity: eager delegate/launch and deferred tool_call reach coord; other T3 and builtin tools miss.
reaches antigravity "$FIX/antigravity-pre-delegate.json"
reaches antigravity "$FIX/antigravity-post-delegate.json"
reaches antigravity "$FIX/antigravity-pre-launch.json"
for tool in mcp_t3-code_delegate_task mcp_t3-code_t3_thread_launch mcp_t3-code_tool_call; do
    reaches antigravity "$FIX/antigravity-pre-delegate.json" "$tool"
    reaches antigravity "$FIX/antigravity-post-delegate.json" "$tool"
done
for tool in mcp_t3-code_orchestrator_capabilities mcp_t3-code_task_status mcp_t3-code_tool_search run_command read_file; do
    misses antigravity "$FIX/antigravity-pre-delegate.json" "$tool"
    misses antigravity "$FIX/antigravity-post-delegate.json" "$tool"
done

# --- mise pin, credentials, coord config, host gating -----------------------------
grep -qF "credential_command = 'gh auth token --hostname \"\$MISE_CREDENTIAL_HOST\"'" "$HERE/dot_config/mise/config.toml" \
    || fail "mise credential_command must pass MISE_CREDENTIAL_HOST to gh"
grep -q 'github:jkp/coord' "$HERE/dot_config/mise/config.toml" && fail "coord is pinned for every machine (CI can't read the private repo)"
grep -qx '"github:jkp/coord" = "0.2.0"' "$HERE/dot_config/mise/conf.d/coord.toml" || fail "coord not pinned at 0.2.0"
managed() { cz --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" managed --include files --exclude encrypted </dev/null; }
for machine in "darwin tkol" "linux orchestra"; do
    # shellcheck disable=SC2086 # two words: os hostname
    m="$(managed $machine)"
    for f in .config/coord/config.toml .config/mise/conf.d/coord.toml "$agy_rel"; do
        grep -qx "$f" <<<"$m" || fail "$machine doesn't get $f"
    done
done
for machine in "darwin agatas-mac" "linux some-box"; do
    # shellcheck disable=SC2086
    if managed $machine | grep -E '^(\.config/(coord/|mise/conf\.d/coord)|\.t3/)'; then fail "$machine gets coord"; fi
done
cfg_tmpl="$HERE/dot_config/coord/config.toml.tmpl"
for host in tkol orchestra; do
    cz --override-data "{\"chezmoi\":{\"hostname\":\"$host\"}}" execute-template <"$cfg_tmpl" >"$WORK/coord-$host.toml"
done
python3 - "$WORK" <<'PY'
import pathlib, sys, tomllib
w = pathlib.Path(sys.argv[1])
for host, beads in (('tkol', '~/Work/personal/coord-beads'), ('orchestra', '~/Development/coord-beads')):
    d = tomllib.loads((w / f'coord-{host}.toml').read_text())
    # Only keys coord 0.2.0 knows: an unknown key fails its whole config. No [lease]: admission off.
    assert d == {'registry': {'beads_dir': beads}}, (host, d)
PY

# --- Codex trust, as Codex itself sees the rendered files (needs codex + node) ----
if command -v codex >/dev/null && command -v node >/dev/null; then
    mkdir -p "$DEST/.codex" "$WORK/proj"
    cp "$FIX/codex-hooks.json" "$DEST/.codex/hooks.json"
    cp "$WORK/x-live.toml" "$codex_toml"
    hooks_list() { CODEX_HOME="$DEST/.codex" node "$HERE/tests/codex-hooks-list.mjs" "$WORK/proj"; }
    trusted() { # every coord hook listed and trusted; foreign hooks.json keys unchanged
        python3 -c '
import json, sys
hooks = json.load(sys.stdin)
coord = [h for h in hooks if "coord hook " in h["command"]]
assert len(coord) == 2, coord
bad = [(h["key"], h["trustStatus"], h["currentHash"]) for h in coord if h["trustStatus"] != "trusted"]
assert not bad, bad
foreign = sorted(h["key"].rsplit("/", 1)[1] for h in hooks if "coord hook " not in h["command"])
assert foreign == sorted(sys.argv[1].split()), foreign
' "$1"
    }
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:user_prompt_submit:0:0" \
        || fail "Codex doesn't trust the rendered coord hooks"
    # Another tool adding hooks to hooks.json moves its own indices, never coord's trust keys.
    python3 - "$DEST/.codex/hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['hooks']['PreToolUse'].insert(0, {'hooks': [{'type': 'command', 'command': 'echo newer', 'timeout': 10}]})
json.dump(d, open(sys.argv[1], 'w'))
PY
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:pre_tool_use:1:0 hooks.json:user_prompt_submit:0:0" \
        || fail "coord trust broke when hooks.json changed"
    # Codex's own config writes, both forms, then a re-render: valid TOML, everyone's trust kept.
    foreign_key='/x/hooks.json:stop:1:0'
    cat "$WORK/x-live.toml" "$WORK/mine.toml" >"$WORK/x-live-mine.toml"
    mine_keys="config.toml:pre_tool_use:1:0 config.toml:user_prompt_submit:0:0"
    for edits in \
        "[{\"keyPath\":\"hooks.state\",\"mergeStrategy\":\"upsert\",\"value\":{\"$foreign_key\":{\"trusted_hash\":\"sha256:aaaa\"}}}]" \
        "[{\"keyPath\":\"hooks.state.\\\"$foreign_key\\\".trusted_hash\",\"mergeStrategy\":\"replace\",\"value\":\"sha256:aaaa\"}]"; do
        cp "$WORK/x-live-mine.toml" "$codex_toml"
        CODEX_HOME="$DEST/.codex" node "$HERE/tests/codex-config-write.mjs" "$edits" || fail "Codex config write failed: $edits"
        render on "$codex" <"$codex_toml" >"$WORK/x-codex-wrote.toml"
        render on "$codex" <"$WORK/x-codex-wrote.toml" >"$WORK/x-codex-again.toml"
        cmp -s "$WORK/x-codex-wrote.toml" "$WORK/x-codex-again.toml" || fail "re-render after a Codex write isn't idempotent: $edits"
        python3 -c 'import sys, tomllib; s = tomllib.load(open(sys.argv[1], "rb"))["hooks"]["state"]; assert s[sys.argv[2]] == {"trusted_hash": "sha256:aaaa"}, s' \
            "$WORK/x-codex-wrote.toml" "$foreign_key" || fail "a Codex trust write didn't survive the re-render: $edits"
        grep -q '^# my own hook$' "$WORK/x-codex-wrote.toml" && grep -q 'echo mine too' "$WORK/x-codex-wrote.toml" \
            || fail "Jamie's inline hook or comment after coord's block was deleted after a Codex write: $edits"
        cp "$WORK/x-codex-wrote.toml" "$codex_toml"
        hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:pre_tool_use:1:0 hooks.json:user_prompt_submit:0:0 $mine_keys" \
            || fail "coord untrusted after a Codex write and re-render: $edits"
    done
    # Over the first wiring (regrouped by Codex, Jamie's hooks after it): coord's two hooks trusted,
    # its old UserPromptSubmit hook gone.
    cp "$WORK/x-v1-mine-out.toml" "$codex_toml"
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:pre_tool_use:1:0 hooks.json:user_prompt_submit:0:0 $mine_keys" \
        || fail "coord untrusted after applying over the first wiring"
else
    echo "SKIP: Codex trust check (needs codex and node)"
fi

# --- e2e: a real coord, through the rendered command strings (needs COORD_BIN) ----
if [[ -n "${COORD_BIN:-}" ]]; then
    mkdir -p "$WORK/bin" "$WORK/state"
    ln -sf "$COORD_BIN" "$WORK/bin/coord"
    printf '[registry]\nbeads_dir = "%s/no-such-beads"\n' "$WORK" >"$WORK/coord.toml"
    run() { # run <claude|codex> <event> <payload> [env...]: the rendered command, as the harness runs it
        local cmd
        cmd="$(awk -F'\t' -v h="$1" -v e="$2" '$1 == h && $2 == e { print $3 }' "$WORK/commands")"
        [[ -n "$cmd" ]] || fail "no rendered $1 $2 command"
        local payload="$3"
        shift 3
        env -i HOME="$WORK" PATH="$WORK/bin:/usr/bin:/bin" COORD_CONFIG="$WORK/coord.toml" \
            COORD_STATE_DIR="$WORK/state" "$@" sh -c "$cmd" <"$payload"
    }
    # Claude delegate from a top-level T3 thread: v0.2 never touches the registry on delegate, so it passes silently.
    delegate="$FIX/claude-pre-delegate.json"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=mcp:e2e-coordinator)"
    [[ -z "$out" ]] || fail "top-level Claude delegate spoke: $out"
    # Claude delegate from a delegated child: denied from its T3 id alone, with a reason.
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    python3 -c 'import json,sys; o=json.loads(sys.argv[1])["hookSpecificOutput"]; assert o["permissionDecision"]=="deny" and o["permissionDecisionReason"], o' "$out" \
        || fail "Claude delegated child wasn't denied through the rendered hook: $out"
    # Plain Claude Code outside T3: no thread id, so coord stays silent.
    out="$(run claude PreToolUse "$delegate")"
    [[ -z "$out" ]] || fail "coord spoke outside T3: $out"
    # Kill switch, real binary: silences the child deny.
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child COORD_HOOKS_OFF=1)"
    [[ -z "$out" ]] || fail "COORD_HOOKS_OFF=1 didn't silence coord: $out"
    mkdir -p "$WORK/.config/coord" && touch "$WORK/.config/coord/hooks-off"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    [[ -z "$out" ]] || fail "~/.config/coord/hooks-off didn't silence coord: $out"
    rm "$WORK/.config/coord/hooks-off"
    # Codex session with no `coord register` session record: denied with the fix.
    out="$(run codex PreToolUse "$FIX/codex-pre-delegate.json")"
    grep -q 'coord register' <<<"$out" || fail "Codex delegate without coord register wasn't told to run coord register: $out"
    # PostToolUse on delegate_task is a silent no-op in v0.2 (children aren't stored in beads).
    out="$(run claude PostToolUse "$FIX/claude-post-delegate.json" T3CODE_THREAD_ID=mcp:e2e-coordinator)" \
        || fail "Claude delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Claude delegate result printed: $out"
    out="$(run codex PostToolUse "$FIX/codex-post-delegate.json")" || fail "Codex delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Codex delegate result printed: $out"
    # Antigravity: top-level delegate and outside-T3 pass silently; delegated child gets Antigravity deny JSON; kill switch silences it.
    agy_delegate="$FIX/antigravity-pre-delegate.json"
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=mcp:e2e-coordinator)"
    [[ -z "$out" ]] || fail "top-level Antigravity delegate spoke: $out"
    out="$(run antigravity PreToolUse "$agy_delegate")"
    [[ -z "$out" ]] || fail "Antigravity coord spoke outside T3: $out"
    for p in "$agy_delegate" "$FIX/antigravity-pre-launch.json"; do
        out="$(run antigravity PreToolUse "$p" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
        python3 -c 'import json,sys; o=json.loads(sys.argv[1]); assert o["decision"]=="deny" and o["reason"], o' "$out" \
            || fail "Antigravity delegated child wasn't denied through the rendered hook ($p): $out"
    done
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child COORD_HOOKS_OFF=1)"
    [[ -z "$out" ]] || fail "COORD_HOOKS_OFF=1 didn't silence Antigravity coord: $out"
    mkdir -p "$WORK/.config/coord" && touch "$WORK/.config/coord/hooks-off"
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    [[ -z "$out" ]] || fail "~/.config/coord/hooks-off didn't silence Antigravity coord: $out"
    rm "$WORK/.config/coord/hooks-off"
    out="$(run antigravity PostToolUse "$FIX/antigravity-post-delegate.json" T3CODE_THREAD_ID=mcp:e2e-coordinator)" \
        || fail "Antigravity delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Antigravity delegate result printed: $out"
    echo "PASS: e2e through the rendered commands with $COORD_BIN"
else
    echo "SKIP: e2e with a real coord (set COORD_BIN)"
fi

echo "PASS: coord hooks render idempotently, keep foreign hooks, honour both kill switches; Codex trust matches"
