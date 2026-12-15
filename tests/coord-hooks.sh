#!/bin/bash
# coord (jkp/coord) ships through chezmoi: the binary pin, its config, and the hook
# entries in Claude's settings.json, Codex's config.toml (with their trust), and
# Antigravity's hooks.json.
# Renders only into a temp destination; never touches the real home.
#
#   ./tests/coord-hooks.sh                 # render, merge, kill-switch, shim and gating tests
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
chezmoi_bin="$(command -v chezmoi)"
cz() { "$chezmoi_bin" --source "$HERE" --config "$WORK/none.toml" --persistent-state "$WORK/state.boltdb" \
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
# Stale coord entries (an older bare command, a stale shim command, a handler sharing a group
# with a foreign one) are replaced, never duplicated, and the foreign handler stays.
python3 - "$FIX/claude-settings.json" "$WORK/c-stale-in.json" "$WORK/c-foreign-shim-in.json" <<'PY'
import copy, json, sys
base = json.load(open(sys.argv[1]))
d = copy.deepcopy(base)
d['hooks']['PostToolUse'] = [
    {'matcher': 'old', 'hooks': [{'type': 'command', 'command': 'coord hook PostToolUse', 'timeout': 9}]},
    {'matcher': 'old-shim', 'hooks': [{'type': 'command', 'command': 'c="$HOME/.local/share/mise/shims/coord"; [ -x "$c" ] || c=coord; exec "$c" hook PostToolUse', 'timeout': 9}]},
]
d['hooks']['UserPromptSubmit'][0]['hooks'].append({'type': 'command', 'command': 'coord hook UserPromptSubmit'})
json.dump(d, open(sys.argv[2], 'w'))
# Foreign hooks that mention mise/shims/coord (even with the word "hook") without running coord's managed hook command must survive.
f = copy.deepcopy(base)
f['hooks']['SessionStart'] = [
    {'hooks': [
        {'type': 'command', 'command': '$HOME/.local/share/mise/shims/coord --version', 'timeout': 5},
        {'type': 'command', 'command': '"$HOME/.local/share/mise/shims/coord" --version && echo "local hook check complete"', 'timeout': 5},
    ]},
]
json.dump(f, open(sys.argv[3], 'w'))
PY
render on "$claude" <"$WORK/c-stale-in.json" >"$WORK/c-stale.json"
render on "$claude" <"$WORK/c-foreign-shim-in.json" >"$WORK/c-foreign-shim-on.json"
render off "$claude" <"$WORK/c-foreign-shim-on.json" >"$WORK/c-foreign-shim-off.json"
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
PRE = 'mcp__t3-code__delegate_task|mcp__t3-code__t3_thread_launch|mcp__t3-code__t3_thread_send|mcp__t3-code__t3_thread_organize|mcp__t3-code__create_threads|mcp__t3-code__pull_request_merge|AskUserQuestion'
POST = 'mcp__t3-code__delegate_task|mcp__t3-code__t3_thread_launch|mcp__t3-code__pull_request_merge'
want = {
    'PreToolUse': [(PRE, 'PreToolUse')],
    'PostToolUse': [(POST, 'PostToolUse')],
}
SHIM_CMD = 'c="$HOME/.local/share/mise/shims/coord"; [ -x "$c" ] || c=coord; exec "$c" hook '
is_coord = lambda cmd: 'coord hook ' in cmd or SHIM_CMD in cmd or 'r="$HOME/.config/coord/run-hook"; ' in cmd
def coord_groups(d):
    out = {}
    for ev, groups in d.get('hooks', {}).items():
        for g in groups:
            for h in g['hooks']:
                if is_coord(h['command']):
                    out.setdefault(ev, []).append((g.get('matcher'), h))
    return out
def check_on(name, block=False):
    got = coord_groups(load(name))
    assert set(got) == set(want), (name, got)
    for ev, entries in want.items():
        assert len(got[ev]) == len(entries), (name, ev, got[ev])
        for (matcher, h), (wm, event) in zip(got[ev], entries):
            assert matcher == wm, (name, ev, matcher)
            assert h['type'] == 'command' and h['timeout'] == 5, h
            blocks = block and ev == 'PreToolUse'
            assert ('onFailure' in h) == blocks, (name, h)
            if blocks:
                assert h['onFailure'] == 'block', h
def foreign(d):
    return {ev: [g for g in gs if not any(is_coord(h['command']) for h in g['hooks'])]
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
# Foreign hooks mentioning mise/shims/coord (even alongside "local hook check complete") survive both on and off.
want_ss = [{'hooks': [
    {'type': 'command', 'command': '$HOME/.local/share/mise/shims/coord --version', 'timeout': 5},
    {'type': 'command', 'command': '"$HOME/.local/share/mise/shims/coord" --version && echo "local hook check complete"', 'timeout': 5},
]}]
for name in ('c-foreign-shim-on.json', 'c-foreign-shim-off.json'):
    ss = load(name)['hooks'].get('SessionStart', [])
    assert ss == want_ss, (name, ss)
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
# Turning host off while toggling onFailureBlock simultaneously must still remove coord's PreToolUse trust table.
render off "$codex" <"$WORK/x-block.toml" false >"$WORK/x-block-to-off-false.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-block-to-off-false.toml" \
    || fail "host off (onFailureBlock=false) after on (onFailureBlock=true) left trust behind: $(diff "$FIX/codex-config.toml" "$WORK/x-block-to-off-false.toml")"
render off "$codex" <"$WORK/x-live.toml" true >"$WORK/x-live-to-off-true.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-live-to-off-true.toml" \
    || fail "host off (onFailureBlock=true) after on (onFailureBlock=false) left trust behind: $(diff "$FIX/codex-config.toml" "$WORK/x-live-to-off-true.toml")"
# A comment mentioning mise/shims/coord (or coord hook) must not trip stray-entry rejection on host-on or host-off.
{ printf '# note: $HOME/.local/share/mise/shims/coord\n# note: coord hook PreToolUse\n'; cat "$FIX/codex-config.toml"; } >"$WORK/x-comment-in.toml"
render on "$codex" <"$WORK/x-comment-in.toml" >"$WORK/x-comment-on.toml"
render off "$codex" <"$WORK/x-comment-on.toml" >"$WORK/x-comment-off.toml"
cmp -s "$WORK/x-comment-in.toml" "$WORK/x-comment-off.toml" \
    || fail "Codex comment mentioning mise/shims/coord didn't round-trip cleanly: $(diff "$WORK/x-comment-in.toml" "$WORK/x-comment-off.toml")"
# Foreign hooks mentioning mise/shims/coord + "hook" (single-quoted right after coord's block, and double-quoted elsewhere)
# must NOT be absorbed into coord's block or rejected as stray coord hooks, on both host-on and host-off.
python3 - "$WORK/x-live.toml" "$codex_toml" "$WORK/x-foreign-shim-in.toml" <<'PY'
import pathlib, re, sys
src, cfg = pathlib.Path(sys.argv[1]).read_text(), sys.argv[2]
trust = re.findall(r'\n(\[hooks\.state\."' + re.escape(cfg) + r':[a-z_]+:0:0"\]\ntrusted_hash = "[^"]*"\n)', src)
assert len(trust) == 2, trust
for t in trust:
    src = src.replace('\n' + t, '', 1)
src = src.replace('[hooks.state]\n\n', '[hooks.state]\n\n' + '\n'.join(trust) + '\n', 1)
foreign_hooks = (
    '\n[[hooks.PreToolUse]]\nmatcher = "Bash"\n\n[[hooks.PreToolUse.hooks]]\ntype = "command"\n'
    'command = \'"$HOME/.local/share/mise/shims/coord" --version && echo "local hook check complete"\'\n'
    'timeout = 5\n\n'
    '[[hooks.UserPromptSubmit]]\n\n[[hooks.UserPromptSubmit.hooks]]\ntype = "command"\n'
    'command = "\\"$HOME/.local/share/mise/shims/coord\\" --version && echo \\"local hook check complete\\""\n'
    'timeout = 5\n'
)
pathlib.Path(sys.argv[3]).write_text(src + foreign_hooks)
PY
render on "$codex" <"$WORK/x-foreign-shim-in.toml" >"$WORK/x-foreign-shim-on.toml"
cmp -s "$WORK/x-foreign-shim-in.toml" "$WORK/x-foreign-shim-on.toml" \
    || fail "Codex foreign shim+hook command wasn't preserved on host-on: $(diff "$WORK/x-foreign-shim-in.toml" "$WORK/x-foreign-shim-on.toml")"
render off "$codex" <"$WORK/x-foreign-shim-on.toml" >"$WORK/x-foreign-shim-off.toml"
python3 - "$WORK/x-foreign-shim-off.toml" <<'PY'
import pathlib, sys, tomllib
d = tomllib.loads(pathlib.Path(sys.argv[1]).read_text())
want = '"$HOME/.local/share/mise/shims/coord" --version && echo "local hook check complete"'
assert d['hooks']['PreToolUse'][0]['hooks'][0]['command'] == want, d['hooks']
assert d['hooks']['UserPromptSubmit'][0]['hooks'][0]['command'] == want, d['hooks']
PY
# A coord entry outside the managed block (markers lost, or multiline TOML strings '''...''' / """...""")
# fails the apply on both host-on and host-off rather than duplicating or leaking trust keys.
sed '/^# >>> coord hooks/d' "$WORK/x-live.toml" >"$WORK/x-lost.toml"
if render on "$codex" <"$WORK/x-lost.toml" >/dev/null 2>"$WORK/x-lost.err"; then
    fail "Codex modify accepted coord entries outside its block"
fi
grep -q 'outside the managed block' "$WORK/x-lost.err" || fail "unclear error for lost markers: $(cat "$WORK/x-lost.err")"
for ml in "single '''" 'double """'; do
    read -r label q <<<"$ml"
    { cat "$FIX/codex-config.toml"
      printf '\n[[hooks.UserPromptSubmit]]\n\n[[hooks.UserPromptSubmit.hooks]]\ntype = "command"\ncommand = %s\nexec coord hook UserPromptSubmit\n%s\ntimeout = 5\n' "$q" "$q"; } >"$WORK/x-ml-$label.toml"
    for mode in on off; do
        if render "$mode" "$codex" <"$WORK/x-ml-$label.toml" >/dev/null 2>"$WORK/x-ml-$label-$mode.err"; then
            fail "Codex modify ($mode) accepted stray multiline $label-quoted coord hook"
        fi
        grep -q 'outside the managed block' "$WORK/x-ml-$label-$mode.err" \
            || fail "unclear error for stray multiline $label-quoted hook ($mode): $(cat "$WORK/x-ml-$label-$mode.err")"
    done
done
# A host that applied the first wiring (codex-config-v1.toml: release matchers, a UserPromptSubmit group
# and its trust table) gets exactly what a fresh apply gives, and host off still gives back the original.
sed "s|/Users/me/.codex/config.toml|$codex_toml|" "$FIX/codex-config-v1.toml" >"$WORK/x-v1-in.toml"
grep -q "$codex_toml:user_prompt_submit:0:0" "$WORK/x-v1-in.toml" || fail "codex-config-v1.toml lost its UserPromptSubmit trust"
render on "$codex" <"$WORK/x-v1-in.toml" >"$WORK/x-v1.toml"
cmp -s "$WORK/x-live.toml" "$WORK/x-v1.toml" || fail "applying over the first Codex wiring left it behind: $(diff "$WORK/x-live.toml" "$WORK/x-v1.toml")"
render off "$codex" <"$WORK/x-v1-in.toml" >"$WORK/x-v1-off.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-v1-off.toml" || fail "host off left the first Codex wiring behind: $(diff "$FIX/codex-config.toml" "$WORK/x-v1-off.toml")"
# A host that applied the v0.2.3 wiring (onFailure = "block", old matchers, bare `exec coord hook`)
# upgrades cleanly and host off removes both retired trust hashes byte-for-byte.
sed "s|/Users/me/.codex/config.toml|$codex_toml|" "$FIX/codex-config-v023.toml" >"$WORK/x-v023-in.toml"
render on "$codex" <"$WORK/x-v023-in.toml" true >"$WORK/x-v023-block.toml"
cmp -s "$WORK/x-block.toml" "$WORK/x-v023-block.toml" || fail "applying over the v0.2.3 Codex wiring left it behind: $(diff "$WORK/x-block.toml" "$WORK/x-v023-block.toml")"
render on "$codex" <"$WORK/x-v023-in.toml" >"$WORK/x-v023.toml"
cmp -s "$WORK/x-live.toml" "$WORK/x-v023.toml" || fail "applying over v0.2.3 Codex wiring (onFailureBlock=false) differs: $(diff "$WORK/x-live.toml" "$WORK/x-v023.toml")"
render off "$codex" <"$WORK/x-v023-in.toml" >"$WORK/x-v023-off.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-v023-off.toml" || fail "host off left the v0.2.3 Codex wiring behind: $(diff "$FIX/codex-config.toml" "$WORK/x-v023-off.toml")"
render off "$codex" <"$WORK/x-v023-in.toml" true >"$WORK/x-v023-off-block.toml"
cmp -s "$FIX/codex-config.toml" "$WORK/x-v023-off-block.toml" || fail "host off (onFailureBlock=true) left the v0.2.3 Codex wiring behind: $(diff "$FIX/codex-config.toml" "$WORK/x-v023-off-block.toml")"

python3 - "$WORK" "$codex_toml" <<'PY'
import hashlib, json, pathlib, sys, tomllib
w, cfg = pathlib.Path(sys.argv[1]), sys.argv[2]
load = lambda n: tomllib.loads((w / n).read_text())
PRE = '^mcp__t3_code[a-z_]*__(delegate_task|t3_thread_launch|t3_thread_send|t3_thread_organize|create_threads|pull_request_merge)$'
POST = '^mcp__t3_code[a-z_]*__(delegate_task|t3_thread_launch|pull_request_merge)$'
want = [('PreToolUse', 'pre_tool_use', PRE), ('PostToolUse', 'post_tool_use', POST)]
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
        assert h['type'] == 'command' and h['timeout'] == 5, h
        assert ('onFailure' in h) == (block and event == 'PreToolUse'), (name, h)
        key = f'{cfg}:{label}:0:0'
        assert d['hooks']['state'][key]['trusted_hash'] == codex_hash(label, matcher, h), (name, key)
    assert 'UserPromptSubmit' not in d['hooks'], (name, d['hooks']['UserPromptSubmit'])
    assert f'{cfg}:user_prompt_submit:0:0' not in d['hooks']['state'], name
for name in ('x-empty.toml', 'x-live.toml', 'x-later.toml', 'x-v1.toml', 'x-v023.toml'):
    check_on(name)
for name in ('x-block.toml', 'x-v023-block.toml'):
    check_on(name, block=True)
live = load('x-live.toml')
assert live['hooks']['state']['/Users/me/.codex/hooks.json:stop:0:0']['trusted_hash'].startswith('sha256:576e9604')
assert live['features']['hooks'] is True and live['plugins']['ponytail@ponytail']['enabled'] is True
off = load('x-off.toml')
assert not any(k in off.get('hooks', {}) for k, _, _ in want), off['hooks']
assert not any(k.startswith(cfg) for k in off['hooks']['state']), off['hooks']['state']
assert off['projects']['/later']['trust_level'] == 'trusted'
off_text = (w / 'x-off.toml').read_text()
assert 'coord hook' not in off_text and 'mise/shims/coord' not in off_text and 'run-hook' not in off_text
# Model the shim wiring (the command before run-hook) in both failure modes.
shim_cmd = lambda ev: f'if [ -e "$HOME/.config/coord/hooks-off" ] || [ "${{COORD_HOOKS_OFF:-}}" = 1 ]; then exec cat >/dev/null; fi; c="$HOME/.local/share/mise/shims/coord"; [ -x "$c" ] || c=coord; exec "$c" hook {ev}'
for variant in ('live', 'block'):
    src = (w / f'x-{variant}.toml').read_text()
    d = load(f'x-{variant}.toml')
    for event, label, matcher in want:
        h = d['hooks'][event][0]['hooks'][0]
        old_h = dict(h, command=shim_cmd(event))
        assert h['command'] in src, (variant, event)
        src = src.replace(codex_hash(label, matcher, h), codex_hash(label, matcher, old_h)).replace(h['command'], old_h['command'])
    (w / f'x-shim-{variant}.toml').write_text(src)
# Model the prior trusted matcher (it ran the shim command) in both failure modes.
for variant in ('live', 'block'):
    src = (w / f'x-shim-{variant}.toml').read_text()
    h = load(f'x-shim-{variant}.toml')['hooks']['PreToolUse'][0]['hooks'][0]
    matcher = PRE.replace('|pull_request_merge', '')
    old_hash = codex_hash('pre_tool_use', matcher, h)
    new_hash = codex_hash('pre_tool_use', PRE, h)
    (w / f'x-prev-{variant}.toml').write_text(src.replace(PRE, matcher).replace(new_hash, old_hash))
PY
for variant in live block; do
    block=false
    [[ "$variant" == block ]] && block=true
    render on "$codex" <"$WORK/x-shim-$variant.toml" "$block" >"$WORK/x-shim-$variant-on.toml"
    cmp -s "$WORK/x-$variant.toml" "$WORK/x-shim-$variant-on.toml" \
        || fail "applying over the shim $variant Codex wiring left it behind: $(diff "$WORK/x-$variant.toml" "$WORK/x-shim-$variant-on.toml")"
    render off "$codex" <"$WORK/x-shim-$variant.toml" >"$WORK/x-shim-$variant-off.toml"
    cmp -s "$FIX/codex-config.toml" "$WORK/x-shim-$variant-off.toml" \
        || fail "host off left the shim $variant Codex wiring's trust behind: $(diff "$FIX/codex-config.toml" "$WORK/x-shim-$variant-off.toml")"
done
for variant in live block; do
    render off "$codex" <"$WORK/x-prev-$variant.toml" >"$WORK/x-prev-$variant-off.toml"
    cmp -s "$FIX/codex-config.toml" "$WORK/x-prev-$variant-off.toml" \
        || fail "host off left the previous $variant Codex trust hash behind"
done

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
PRE = '^(mcp_t3-code_|mcp_t3_code_direct_|mcp_t3_code_)(delegate_task|t3_thread_launch|t3_thread_send|t3_thread_organize|create_threads|pull_request_merge|tool_call)$|^ask_question$'
POST = '^(mcp_t3-code_|mcp_t3_code_direct_|mcp_t3_code_)(delegate_task|t3_thread_launch|pull_request_merge|tool_call)$'
want_matchers = {'PreToolUse': PRE, 'PostToolUse': POST}
live_in = json.loads((fix / 'antigravity-hooks.json').read_text())
for name in ('a-empty.json', 'a-live.json', 'a-stale.json'):
    d = load(name)
    coord = d['coord']
    assert set(coord) == {'PreToolUse', 'PostToolUse'}, (name, coord)
    for ev in ('PreToolUse', 'PostToolUse'):
        [g] = coord[ev]
        assert g['matcher'] == want_matchers[ev], (name, ev, g)
        [h] = g['hooks']
        assert h['type'] == 'command' and h['timeout'] == 5, (name, ev, h)
        assert 'onFailure' not in h, (name, ev, h)
live = load('a-live.json')
assert live['lint-checker'] == live_in['lint-checker'], live
off = load('a-off.json')
assert off == live_in, off
PY

# --- Kill switch & mise shim preference, through the exact rendered commands ---
mkdir -p "$WORK/stub"
cat >"$WORK/stub/coord" <<EOF
#!/bin/sh
printf 'path:%s\n' "\$*" >>"$WORK/stub.log"
cat >>"$WORK/stub.log"
EOF
chmod +x "$WORK/stub/coord"
mkdir -p "$WORK/shim-home/.local/share/mise/shims"
cat >"$WORK/shim-home/.local/share/mise/shims/coord" <<EOF
#!/bin/sh
printf 'shim:%s\n' "\$*" >>"$WORK/stub.log"
cat >>"$WORK/stub.log"
EOF
chmod +x "$WORK/shim-home/.local/share/mise/shims/coord"
mkdir -p "$WORK/nonexec-shim-home/.local/share/mise/shims"
printf '#!/bin/sh\necho should-not-run\n' >"$WORK/nonexec-shim-home/.local/share/mise/shims/coord"
chmod 644 "$WORK/nonexec-shim-home/.local/share/mise/shims/coord"
# The hook commands run ~/.config/coord/run-hook, rendered for the pinned coord.
PIN="$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["tools"]["github:jkp/coord"])' \
    "$HERE/dot_config/mise/conf.d/coord.toml")"
pinned_rel=".local/share/mise/installs/github-jkp-coord/$PIN/coord"
render on "$HERE/dot_config/coord/executable_run-hook.tmpl" </dev/null >"$WORK/run-hook"
render on "$HERE/dot_config/coord/config.toml.tmpl" </dev/null >"$WORK/coord-config"
with_run_hook() { # with_run_hook <home>...: install the rendered run-hook and coord config
    local h
    for h; do
        mkdir -p "$h/.config/coord"
        install -m 755 "$WORK/run-hook" "$h/.config/coord/run-hook"
        install -m 644 "$WORK/coord-config" "$h/.config/coord/config.toml"
    done
}
mkdir -p "$WORK/on-home/$(dirname "$pinned_rel")" "$WORK/on-home/.local/share/mise/shims" "$WORK/path-home"
cat >"$WORK/on-home/$pinned_rel" <<EOF
#!/bin/sh
printf 'pinned:%s\n' "\$*" >>"$WORK/stub.log"
cat >>"$WORK/stub.log"
EOF
chmod +x "$WORK/on-home/$pinned_rel"
cp "$WORK/shim-home/.local/share/mise/shims/coord" "$WORK/on-home/.local/share/mise/shims/coord"
with_run_hook "$WORK/on-home" "$WORK/path-home" "$WORK/shim-home" "$WORK/nonexec-shim-home"

python3 - "$WORK/c-live.json" "$WORK/x-live.toml" "$WORK/a-live.json" >"$WORK/commands" <<'PY'
import json, sys, tomllib
c = json.load(open(sys.argv[1]))['hooks']
x = tomllib.load(open(sys.argv[2], 'rb'))['hooks']
a = json.load(open(sys.argv[3]))['coord']
SHIM_CMD = 'c="$HOME/.local/share/mise/shims/coord"; [ -x "$c" ] || c=coord; exec "$c" hook '
is_coord = lambda cmd: 'coord hook ' in cmd or SHIM_CMD in cmd or 'r="$HOME/.config/coord/run-hook"; ' in cmd
for harness, hooks in (('claude', c), ('codex', x), ('antigravity', a)):
    for ev in ('PreToolUse', 'PostToolUse'):
        for g in hooks[ev]:
            for h in g['hooks']:
                if is_coord(h['command']):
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
    # The pinned coord wins over the mise shim and PATH.
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/on-home" PATH="$WORK/stub:$PATH" sh -c "$command" <<<'{"probe":1}'
    [[ "$(cat "$WORK/stub.log")" == "pinned:hook $event"$'\n''{"probe":1}' ]] \
        || fail "$command didn't run the pinned coord: $(cat "$WORK/stub.log")"
    # Without the pinned coord or a mise shim in $HOME, a non-merge event falls back cleanly to `coord` on PATH.
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/path-home" PATH="$WORK/stub:$PATH" sh -c "$command" <<<'{"probe":1}'
    [[ "$(cat "$WORK/stub.log")" == "path:hook $event"$'\n''{"probe":1}' ]] \
        || fail "$command didn't fall back to PATH coord: $(cat "$WORK/stub.log")"
    # A non-executable file at the shim path also falls back to PATH.
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/nonexec-shim-home" PATH="$WORK/stub:$PATH" sh -c "$command" <<<'{"probe":1}'
    [[ "$(cat "$WORK/stub.log")" == "path:hook $event"$'\n''{"probe":1}' ]] \
        || fail "$command didn't skip non-executable shim: $(cat "$WORK/stub.log")"
    # When $HOME/.local/share/mise/shims/coord exists and is executable, it wins over PATH.
    : >"$WORK/stub.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/shim-home" PATH="$WORK/stub:$PATH" sh -c "$command" <<<'{"probe":1}'
    [[ "$(cat "$WORK/stub.log")" == "shim:hook $event"$'\n''{"probe":1}' ]] \
        || fail "$command didn't prefer the mise shim over PATH: $(cat "$WORK/stub.log")"
done <"$WORK/commands"

# --- Matchers: which payloads reach coord at all -----------------------------------
# Every rendered command whose event and matcher fit a payload, as the harness picks them.
# Claude treats a matcher made only of [A-Za-z0-9_,\- |] as an exact `|`-separated tool list;
# Codex and Antigravity use anchored regexes so longer tool names never match.
dispatch() { # dispatch <claude|codex|antigravity> <payload> [tool_name]
    python3 - "$WORK/c-live.json" "$WORK/x-live.toml" "$WORK/a-live.json" "$@" <<'PY'
import json, re, sys, tomllib
c = json.load(open(sys.argv[1]))['hooks']
x = tomllib.load(open(sys.argv[2], 'rb'))['hooks']
a = json.load(open(sys.argv[3]))['coord']
harness = sys.argv[4]
p = json.load(open(sys.argv[5]))
event = p.get('hook_event_name') or p.get('hookEventName')
tool = sys.argv[6] if len(sys.argv) > 6 else (p.get('tool_name') or (p.get('toolCall') or {}).get('name', ''))
SHIM_CMD = 'c="$HOME/.local/share/mise/shims/coord"; [ -x "$c" ] || c=coord; exec "$c" hook '
is_coord = lambda cmd: 'coord hook ' in cmd or SHIM_CMD in cmd or 'r="$HOME/.config/coord/run-hook"; ' in cmd
for g in {'claude': c, 'codex': x, 'antigravity': a}[harness].get(event, []):
    m = g.get('matcher')
    for h in g['hooks']:
        if not is_coord(h['command']):
            continue
        if m is None:
            hit = True
        elif harness == 'claude' and re.fullmatch(r'[A-Za-z0-9_,\- |]+', m):
            hit = tool in m.split('|')
        else:
            hit = bool(re.search(m, tool))
            assert hit == bool(re.fullmatch(m, tool)), (harness, m, tool)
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
    [[ "$(head -1 "$WORK/stub.log")" == "pinned:hook $(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p.get("hook_event_name") or p["hookEventName"])' "$2")" ]] \
        && cmp -s <(tail -n +2 "$WORK/stub.log") "$2" || fail "$* didn't reach coord with its payload"
}
misses() { # misses <claude|codex|antigravity> <payload> [tool_name]: no coord command runs
    local cmds
    cmds="$(dispatch "$@")" || fail "dispatch failed: $*"
    [[ -z "$cmds" ]] || fail "$* reached coord: $cmds"
}
printf '{"hook_event_name":"UserPromptSubmit","prompt":"hi"}' >"$WORK/prompt.json"
# Codex: T3's server is t3_code or t3_code_direct (the spike's 12/2 probe called mcp__t3_code_direct__*).
reaches codex "$FIX/codex-pre-delegate.json"
reaches codex "$FIX/codex-post-delegate.json"
for server in t3_code t3_code_direct; do
    for tool in delegate_task t3_thread_launch; do
        reaches codex "$FIX/codex-pre-delegate.json" "mcp__${server}__$tool"
        reaches codex "$FIX/codex-post-delegate.json" "mcp__${server}__$tool"
    done
    for tool in t3_thread_send t3_thread_organize create_threads; do
        reaches codex "$FIX/codex-pre-delegate.json" "mcp__${server}__$tool"
        misses codex "$FIX/codex-post-delegate.json" "mcp__${server}__$tool"
    done
    reaches codex "$FIX/codex-pre-delegate.json" "mcp__${server}__pull_request_merge"
    reaches codex "$FIX/codex-post-delegate.json" "mcp__${server}__pull_request_merge"
    for tool in task_status t3_thread_read task_cancel t3_thread_wait t3_thread_list t3_thread_send_status t3_thread_launch_extra; do
        misses codex "$FIX/codex-pre-delegate.json" "mcp__${server}__$tool"
        misses codex "$FIX/codex-post-delegate.json" "mcp__${server}__$tool"
    done
done
# Claude: merge reaches both hook events.
reaches claude "$FIX/claude-pre-delegate.json" mcp__t3-code__pull_request_merge
reaches claude "$FIX/claude-post-delegate.json" mcp__t3-code__pull_request_merge
reaches claude "$FIX/claude-pre-delegate.json"
reaches claude "$FIX/claude-post-delegate.json"
reaches claude "$FIX/claude-pre-delegate.json" mcp__t3-code__t3_thread_launch
reaches claude "$FIX/claude-post-delegate.json" mcp__t3-code__t3_thread_launch
for tool in mcp__t3-code__t3_thread_send mcp__t3-code__t3_thread_organize mcp__t3-code__create_threads AskUserQuestion; do
    reaches claude "$FIX/claude-pre-delegate.json" "$tool"
    misses claude "$FIX/claude-post-delegate.json" "$tool"
done
for tool in task_status t3_thread_read task_cancel t3_thread_wait t3_thread_send_status t3_thread_launch_extra; do
    misses claude "$FIX/claude-pre-delegate.json" "mcp__t3-code__$tool"
    misses claude "$FIX/claude-post-delegate.json" "mcp__t3-code__$tool"
done
for tool in mcp__t3_code__delegate_task mcp__t3_code_direct__t3_thread_launch AskUserQuestionExtra Bash; do
    misses claude "$FIX/claude-pre-delegate.json" "$tool"
    misses claude "$FIX/claude-post-delegate.json" "$tool"
done
misses codex "$FIX/codex-post-delegate.json" Bash
misses codex "$FIX/codex-pre-delegate.json" AskUserQuestion
misses claude "$WORK/prompt.json"
misses codex "$WORK/prompt.json"
# Antigravity: PreToolUse guards direct T3 tools (all 3 prefixes coord accepts), deferred tool_call, and ask_question;
# PostToolUse only delegate, launch, merge and tool_call. Anchors block suffix matches.
reaches antigravity "$FIX/antigravity-pre-delegate.json"
reaches antigravity "$FIX/antigravity-post-delegate.json"
reaches antigravity "$FIX/antigravity-pre-launch.json"
for prefix in mcp_t3-code_ mcp_t3_code_ mcp_t3_code_direct_; do
    for tool in delegate_task t3_thread_launch tool_call; do
        reaches antigravity "$FIX/antigravity-pre-delegate.json" "${prefix}${tool}"
        reaches antigravity "$FIX/antigravity-post-delegate.json" "${prefix}${tool}"
    done
    for tool in t3_thread_send t3_thread_organize create_threads; do
        reaches antigravity "$FIX/antigravity-pre-delegate.json" "${prefix}${tool}"
        misses antigravity "$FIX/antigravity-post-delegate.json" "${prefix}${tool}"
    done
    reaches antigravity "$FIX/antigravity-pre-delegate.json" "${prefix}pull_request_merge"
    reaches antigravity "$FIX/antigravity-post-delegate.json" "${prefix}pull_request_merge"
    for tool in t3_thread_send_status t3_thread_launch_extra; do
        misses antigravity "$FIX/antigravity-pre-delegate.json" "${prefix}${tool}"
        misses antigravity "$FIX/antigravity-post-delegate.json" "${prefix}${tool}"
    done
done
reaches antigravity "$FIX/antigravity-pre-delegate.json" ask_question
misses antigravity "$FIX/antigravity-post-delegate.json" ask_question
for tool in mcp_t3-code_orchestrator_capabilities mcp_t3-code_task_status mcp_t3-code_tool_search ask_question_extra run_command read_file; do
    misses antigravity "$FIX/antigravity-pre-delegate.json" "$tool"
    misses antigravity "$FIX/antigravity-post-delegate.json" "$tool"
done

# --- A merge never reaches a coord older than the pin -------------------------------
# coord before 0.3.6 has no merge gate: it answers a merge like any tool it doesn't handle, with no output and
# exit 0, which every harness reads as allow. Without the pinned coord, the hook must refuse the merge itself.
old_coord() { # old_coord <path>: a coord 0.3.5 stand-in that logs the hook calls reaching it
    mkdir -p "$(dirname "$1")"
    cat >"$1" <<EOF
#!/bin/sh
if [ "\$1" = --version ]; then echo 'coord 0.3.5'; exit 0; fi
printf '%s\n' "\$*" >>"$WORK/old.log"
cat >/dev/null
EOF
    chmod +x "$1"
}
old_coord "$WORK/old-shim-home/.local/share/mise/shims/coord"
old_coord "$WORK/old-path/coord"
mkdir -p "$WORK/bare-home"
with_run_hook "$WORK/old-shim-home" "$WORK/bare-home"
python3 - "$FIX" "$WORK" <<'PY'
import json, pathlib, sys
fix, w = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
args = {'repository': 'example/repo', 'number': 42}
for harness, tool in (('claude', 'mcp__t3-code__pull_request_merge'), ('codex', 'mcp__t3_code__pull_request_merge')):
    for ev in ('pre', 'post'):
        p = json.loads((fix / f'{harness}-{ev}-delegate.json').read_text())
        p['tool_name'], p['tool_input'] = tool, args
        (w / f'{harness}-{ev}-merge.json').write_text(json.dumps(p))
for ev in ('pre', 'post'):
    p = json.loads((fix / f'antigravity-{ev}-delegate.json').read_text())
    p['toolCall'].update(name='mcp_t3-code_pull_request_merge', args=args)
    (w / f'antigravity-{ev}-merge.json').write_text(json.dumps(p))
    # Antigravity's deferred tool_call proxy names the tool in its arguments.
    p['toolCall'].update(name='mcp_t3-code_tool_call', args={'name': 'pull_request_merge', 'arguments': args})
    (w / f'antigravity-{ev}-proxy-merge.json').write_text(json.dumps(p))
PY
hook_cmd() { awk -F'\t' -v h="$1" -v e="$2" '$1 == h && $2 == e { print $3 }' "$WORK/commands"; }
refused() { # refused <harness> <home> <PATH> <payload> [word...]: a deny in the harness's own format whose reason
    # carries each word (by default the pinned version and `mise install`)
    local out
    : >"$WORK/old.log"
    # stderr is the harness's log, not the decision: a broken coord's shell error lands there.
    out="$(env -u COORD_HOOKS_OFF HOME="$2" PATH="$3" sh -c "$(hook_cmd "$1" PreToolUse)" <"$4" 2>"$WORK/hook.err")" \
        || fail "$1 merge ($2, PATH=$3) exits non-zero, which the harness doesn't read as a refusal: $(cat "$WORK/hook.err")"
    [[ ! -s "$WORK/old.log" ]] || fail "$1 merge reached an older coord: $(cat "$WORK/old.log")"
    local words=("${@:5}")
    [[ ${#words[@]} -gt 0 ]] || words=("$PIN" "mise install")
    python3 - "$1" "$out" "${words[@]}" <<'PY' || fail "$1 merge ($2, PATH=$3) was not refused with the fix: $out"
import json, sys
harness, raw, *words = sys.argv[1:]
o = json.loads(raw)
if harness == 'antigravity':
    assert o['decision'] == 'deny', o
    reason = o['reason']
else:
    h = o['hookSpecificOutput']
    assert h['hookEventName'] == 'PreToolUse' and h['permissionDecision'] == 'deny', o
    reason = h['permissionDecisionReason']
assert all(w in reason for w in words), (words, reason)
PY
}
runs_old() { # runs_old <harness> <event> <payload>: the event still reaches the installed older coord
    : >"$WORK/old.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/old-shim-home" PATH=/usr/bin:/bin sh -c "$(hook_cmd "$1" "$2")" <"$3" >/dev/null \
        || fail "$1 $2 with an older coord exits non-zero"
    [[ "$(cat "$WORK/old.log")" == "hook $2" ]] || fail "$1 $2 didn't reach the older coord: $(cat "$WORK/old.log")"
}
for harness in claude codex antigravity; do
    merges=("$WORK/$harness-pre-merge.json")
    [[ "$harness" == antigravity ]] && merges+=("$WORK/antigravity-pre-proxy-merge.json")
    for merge in "${merges[@]}"; do
        refused "$harness" "$WORK/old-shim-home" /usr/bin:/bin "$merge"
        refused "$harness" "$WORK/bare-home" "$WORK/old-path:/usr/bin:/bin" "$merge"
        refused "$harness" "$WORK/bare-home" /usr/bin:/bin "$merge"
    done
    # Everything else runs the installed coord as before: a delegation, and the merge's PostToolUse checkpoint.
    runs_old "$harness" PreToolUse "$FIX/$harness-pre-delegate.json"
    runs_old "$harness" PostToolUse "$WORK/$harness-post-merge.json"
    # With no coord at all, a delegation fails as it did before: non-zero, nothing on stdout.
    if out="$(env -u COORD_HOOKS_OFF HOME="$WORK/bare-home" PATH=/usr/bin:/bin \
        sh -c "$(hook_cmd "$harness" PreToolUse)" <"$FIX/$harness-pre-delegate.json" 2>/dev/null)"; then
        fail "$harness delegation with no coord exited 0"
    fi
    [[ -z "$out" ]] || fail "$harness delegation with no coord printed: $out"
done
echo "PASS: without the pinned coord, merges are refused and other events run the installed coord as before"

# A merge is read from the called tool's name, as coord reads it, never from text: a delegation that mentions
# pull_request_merge is not a merge, directly or through Antigravity's tool_call proxy.
python3 - "$FIX" "$WORK" <<'PY'
import json, pathlib, sys
fix, w = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
task = 'Review the PR, then call pull_request_merge with {"tool_name": "mcp__t3-code__pull_request_merge"}.'
for harness in ('claude', 'codex'):
    p = json.loads((fix / f'{harness}-pre-delegate.json').read_text())
    p['tool_input'] = {'task': task}
    (w / f'{harness}-pre-mention.json').write_text(json.dumps(p))
p = json.loads((fix / 'antigravity-pre-delegate.json').read_text())
p['toolCall']['args'] = {'task': task}
(w / 'antigravity-pre-mention.json').write_text(json.dumps(p))
p['toolCall'].update(name='mcp_t3-code_tool_call', args={'name': 'delegate_task', 'arguments': {'task': task}})
(w / 'antigravity-pre-proxy-mention.json').write_text(json.dumps(p))
PY
for harness in claude codex antigravity; do
    runs_old "$harness" PreToolUse "$WORK/$harness-pre-mention.json"
done
runs_old antigravity PreToolUse "$WORK/antigravity-pre-proxy-mention.json"
echo "PASS: a delegation that mentions pull_request_merge is not refused as a merge"

# An installed but broken pinned coord never lets a merge through either (Antigravity runs a tool whose hook
# fails): a failure or a non-decision on a merge is a deny. coord's own pass and decisions reach the harness.
pinned_stub() { # pinned_stub <home> <script>: the pinned install, as a script
    mkdir -p "$(dirname "$1/$pinned_rel")"
    printf '%s\n' "$2" >"$1/$pinned_rel"
    chmod +x "$1/$pinned_rel"
}
pinned_stub "$WORK/noint-home" '#!/nonexistent/interpreter'
pinned_stub "$WORK/exit70-home" $'#!/bin/sh\ncat >/dev/null\nexit 70'
pinned_stub "$WORK/garbled-home" $'#!/bin/sh\ncat >/dev/null\necho not a decision'
pinned_stub "$WORK/braces-home" $'#!/bin/sh\ncat >/dev/null\necho \'{not json}\''
pinned_stub "$WORK/array-home" $'#!/bin/sh\ncat >/dev/null\necho \'["not", "an object"]\''
pinned_stub "$WORK/pass-home" $'#!/bin/sh\ncat >/dev/null'
pinned_stub "$WORK/decides-home" $'#!/bin/sh\ncat >/dev/null\necho \'{"decided": "by coord"}\''
with_run_hook "$WORK"/{noint,exit70,garbled,braces,array,pass,decides}-home
hook_out() { # hook_out <harness> <event> <home> <payload>: stdout of the rendered command; its status is $?
    env -u COORD_HOOKS_OFF HOME="$3" PATH=/usr/bin:/bin sh -c "$(hook_cmd "$1" "$2")" <"$4" 2>/dev/null
}
for harness in claude codex antigravity; do
    for home in noint exit70 garbled braces array; do
        refused "$harness" "$WORK/$home-home" /usr/bin:/bin "$WORK/$harness-pre-merge.json"
    done
    out="$(hook_out "$harness" PreToolUse "$WORK/pass-home" "$WORK/$harness-pre-merge.json")" \
        || fail "$harness: coord's pass on a merge exits non-zero"
    [[ -z "$out" ]] || fail "$harness: coord's pass on a merge was changed into: $out"
    out="$(hook_out "$harness" PreToolUse "$WORK/decides-home" "$WORK/$harness-pre-merge.json")" \
        || fail "$harness: coord's decision on a merge exits non-zero"
    [[ "$out" == '{"decided": "by coord"}' ]] || fail "$harness: coord's decision on a merge was changed into: $out"
    # Any other event keeps coord's own exit status and output, as before.
    status=0
    out="$(hook_out "$harness" PreToolUse "$WORK/exit70-home" "$FIX/$harness-pre-delegate.json")" || status=$?
    [[ "$status" -eq 70 && -z "$out" ]] || fail "$harness delegation with a failing coord: exit $status, output: $out"
done
echo "PASS: a pinned coord that fails or gives no decision on a merge gets it refused"

# coord reads its merge gate from COORD_CONFIG, else ~/.config/coord/config.toml, and passes every merge when that
# has none: a restore that kept run-hook and coord but lost the config must not open the gate. The check reads
# the TOML with tomllib (Python 3.11+), else the [hook] line chezmoi renders: run it with each kind of python3.
mkdir -p "$WORK/py-tomllib" "$WORK/py-lines"
while read -r py; do
    [[ "$py" == */shims/* ]] && continue
    if "$py" -c 'import tomllib' 2>/dev/null; then dir="$WORK/py-tomllib"; else dir="$WORK/py-lines"; fi
    [[ -e "$dir/python3" ]] || ln -s "$py" "$dir/python3"
done < <(type -ap python3)
pinned_stub "$WORK/cfg-home" $'#!/bin/sh\ncat >/dev/null'
with_run_hook "$WORK/cfg-home"
cfg="$WORK/cfg-home/.config/coord/config.toml"
merge_out() { # merge_out <harness> <PATH> [env...]: the rendered PreToolUse command's stdout on a merge, in cfg-home
    local harness="$1" path="$2"
    shift 2
    env -u COORD_HOOKS_OFF -u COORD_CONFIG HOME="$WORK/cfg-home" PATH="$path" "$@" \
        sh -c "$(hook_cmd "$harness" PreToolUse)" <"$WORK/$harness-pre-merge.json"
}
for pydir in "$WORK/py-tomllib" "$WORK/py-lines"; do
    if [[ ! -e "$pydir/python3" ]]; then
        echo "SKIP: the coord config check with a ${pydir##*/py-} python3 (none installed)"
        continue
    fi
    path="$pydir:/usr/bin:/bin"
    for harness in claude codex antigravity; do
        install -m 644 "$WORK/coord-config" "$cfg"
        out="$(merge_out "$harness" "$path")" || fail "$harness merge with the rendered config exits non-zero"
        [[ -z "$out" ]] || fail "$harness merge with the rendered config didn't reach coord's pass: $out"
        n=0
        for config in - $'[registry]\nbeads_dir = "~/coord-beads"\n' $'[hook]\nbudget_ms = 4500\nmerge_check = []\n' \
            $'[registry]\nmerge_check = ["/bin/true"]\n\n[hook]\nbudget_ms = 4500\n' $'[hook]\nmerge_check = [""]\n' $'[hook\n'; do
            n=$((n + 1))
            rm -f "$cfg"
            [[ "$config" == - ]] || printf '%s' "$config" >"$cfg"
            refused "$harness" "$WORK/cfg-home" "$path" "$WORK/$harness-pre-merge.json" merge_check "chezmoi apply"
        done
        # COORD_CONFIG decides which file that is, as it does for coord.
        rm -f "$cfg"
        out="$(merge_out "$harness" "$path" COORD_CONFIG="$WORK/coord-config")" \
            || fail "$harness merge with COORD_CONFIG exits non-zero"
        [[ -z "$out" ]] || fail "$harness merge with COORD_CONFIG naming the rendered config didn't reach coord's pass: $out"
        install -m 644 "$WORK/coord-config" "$cfg"
        out="$(merge_out "$harness" "$path" COORD_CONFIG="$WORK/no-such-config.toml")" || true
        python3 -c 'import json, sys; o = json.loads(sys.argv[1]); assert "deny" in (o.get("decision"), o.get("hookSpecificOutput", {}).get("permissionDecision")), o' "$out" \
            || fail "$harness merge with COORD_CONFIG naming a missing file wasn't refused: $out"
    done
    echo "PASS: a merge is refused when coord's config has no merge gate (${pydir##*/py-} python3)"
done

# A python3 that can't run (like a mise shim in a directory whose mise config isn't trusted, which exits 1 before
# any Python runs) can't say a call isn't a merge: anything that mentions pull_request_merge takes the guarded
# path and is refused, with a reason that points at python3. Calls that don't mention it never need python3.
mkdir -p "$WORK/py-broken"
printf '#!/bin/sh\nexit 1\n' >"$WORK/py-broken/python3"
chmod +x "$WORK/py-broken/python3"
for harness in claude codex antigravity; do
    merges=("$WORK/$harness-pre-merge.json" "$WORK/$harness-pre-mention.json")
    [[ "$harness" == antigravity ]] && merges+=("$WORK/antigravity-pre-proxy-merge.json" "$WORK/antigravity-pre-proxy-mention.json")
    for merge in "${merges[@]}"; do
        refused "$harness" "$WORK/cfg-home" "$WORK/py-broken:/usr/bin:/bin" "$merge" python3
    done
    : >"$WORK/old.log"
    env -u COORD_HOOKS_OFF HOME="$WORK/old-shim-home" PATH="$WORK/py-broken:/usr/bin:/bin" \
        sh -c "$(hook_cmd "$harness" PreToolUse)" <"$FIX/$harness-pre-delegate.json" >/dev/null \
        || fail "$harness delegation with a broken python3 exits non-zero"
    [[ "$(cat "$WORK/old.log")" == "hook PreToolUse" ]] \
        || fail "$harness delegation with a broken python3 didn't reach coord: $(cat "$WORK/old.log")"
done
echo "PASS: with a python3 that can't run, anything mentioning pull_request_merge is refused, and other calls run"

# Without run-hook (an apply cut short, or the file deleted), the hook command itself refuses a merge.
mkdir -p "$WORK/nolauncher-home" "$WORK/nonexec-launcher-home/.config/coord"
install -m 644 "$WORK/run-hook" "$WORK/nonexec-launcher-home/.config/coord/run-hook"
for harness in claude codex antigravity; do
    for home in nolauncher nonexec-launcher; do
        refused "$harness" "$WORK/$home-home" /usr/bin:/bin "$WORK/$harness-pre-merge.json" "chezmoi apply"
        # Other events fail as before: non-zero, nothing on stdout.
        for case in "PreToolUse $FIX/$harness-pre-delegate.json" "PostToolUse $WORK/$harness-post-merge.json"; do
            set -- $case
            if out="$(hook_out "$harness" "$1" "$WORK/$home-home" "$2")"; then
                fail "$harness $1 without run-hook exited 0"
            fi
            [[ -z "$out" ]] || fail "$harness $1 without run-hook printed: $out"
        done
    done
done
echo "PASS: without run-hook, the hook command refuses merges and other events fail as before"

# Run directly rather than through its mise shim, the pinned coord still finds bd: whatever bd PATH has first,
# else the mise shim.
mkdir -p "$WORK/bd-home/.local/share/mise/shims" "$WORK/path-bd"
pinned_stub "$WORK/bd-home" "#!/bin/sh
cat >/dev/null
command -v bd >\"$WORK/bd.log\""
printf '#!/bin/sh\n' >"$WORK/bd-home/.local/share/mise/shims/bd"
printf '#!/bin/sh\n' >"$WORK/path-bd/bd"
chmod +x "$WORK/bd-home/.local/share/mise/shims/bd" "$WORK/path-bd/bd"
with_run_hook "$WORK/bd-home"
for harness in claude codex antigravity; do
    env -u COORD_HOOKS_OFF HOME="$WORK/bd-home" PATH=/usr/bin:/bin \
        sh -c "$(hook_cmd "$harness" PreToolUse)" <"$FIX/$harness-pre-delegate.json" >/dev/null
    [[ "$(cat "$WORK/bd.log")" == "$WORK/bd-home/.local/share/mise/shims/bd" ]] \
        || fail "$harness: the pinned coord didn't find bd through the mise shims: $(cat "$WORK/bd.log")"
    env -u COORD_HOOKS_OFF HOME="$WORK/bd-home" PATH="$WORK/path-bd:/usr/bin:/bin" \
        sh -c "$(hook_cmd "$harness" PreToolUse)" <"$FIX/$harness-pre-delegate.json" >/dev/null
    [[ "$(cat "$WORK/bd.log")" == "$WORK/path-bd/bd" ]] \
        || fail "$harness: the mise shims took bd over PATH's: $(cat "$WORK/bd.log")"
done
echo "PASS: the pinned coord finds bd on PATH, else through the mise shims"

# --- mise pin, credentials, coord config, host gating -----------------------------
grep -qF "credential_command = 'gh auth token --hostname \"\$MISE_CREDENTIAL_HOST\"'" "$HERE/dot_config/mise/config.toml" \
    || fail "mise credential_command must pass MISE_CREDENTIAL_HOST to gh"
grep -q 'github:jkp/coord' "$HERE/dot_config/mise/config.toml" && fail "coord is pinned for every machine (CI can't read the private repo)"
managed() { cz --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" managed --include files --exclude encrypted </dev/null; }
for machine in "darwin tkol" "linux orchestra"; do
    # shellcheck disable=SC2086 # two words: os hostname
    m="$(managed $machine)"
    for f in .config/coord/config.toml .config/coord/run-hook .config/mise/conf.d/coord.toml "$agy_rel" .agents/skills/jamie-merge-gate/check-verdict .agents/skills/jamie-merge-gate/record-verdict .agents/skills/jamie-merge-gate/verdict_store.py .config/jamie-merge-gate/beads-dir; do
        grep -qx "$f" <<<"$m" || fail "$machine doesn't get $f"
    done
done
for machine in "darwin agatas-mac" "linux some-box"; do
    # shellcheck disable=SC2086
    if managed $machine | grep -E '^(\.config/(coord/|mise/conf\.d/coord|jamie-merge-gate/)|\.t3/)'; then fail "$machine gets coord"; fi
done
cfg_tmpl="$HERE/dot_config/coord/config.toml.tmpl"
version_bin="$WORK/version-bin"
mkdir -p "$version_bin"
config_fixture="$(python3 - "$DEST" <<'PY'
import json, sys
print(json.dumps({
    "chezmoi": {"hostname": "testhost", "homeDir": sys.argv[1]},
    "coord": {"hosts": {"testhost": "~/coord-beads"}},
}))
PY
)"
render_config() (
    HOME="$DEST" PATH="$version_bin" cz --override-data "${2:-$config_fixture}" \
        execute-template <"$cfg_tmpl" >"$WORK/coord-$1.toml"
)

render_config missing
cat >"$version_bin/coord" <<'SH'
#!/bin/sh
[ "$1" = --version ] || exit 2
printf '%s\n' "$COORD_VERSION_TEXT"
exit "${COORD_VERSION_STATUS:-0}"
SH
chmod +x "$version_bin/coord"
COORD_VERSION_TEXT='coord 0.3.5' COORD_VERSION_STATUS=1 render_config failed
COORD_VERSION_TEXT='unreadable version' render_config malformed
COORD_VERSION_TEXT='coord 0.3.4' render_config old
COORD_VERSION_TEXT='coord 0.3.5-rc.1' render_config prerelease
COORD_VERSION_TEXT='coord 0.3.5' render_config supported
COORD_VERSION_TEXT='coord 0.4.0' render_config newer
# The merge gate follows the pinned coord, so no runtime probe outcome can drop it from the render.
gated() { # gated <rendered config>...: each has the registry and the merge gate within coord's budget cap
    python3 - "$WORK" "$@" <<'PY'
import pathlib, sys, tomllib
w = pathlib.Path(sys.argv[1])
for path in sys.argv[2:]:
    d = tomllib.loads(pathlib.Path(path).read_text())
    # The checker's store round trip needs more than coord's 3000 ms default, within its 4500 ms cap.
    budget = d.get('hook', {}).pop('budget_ms', None)
    assert isinstance(budget, int) and 3000 < budget <= 4500, (path, budget)
    want = {
        'registry': {'beads_dir': '~/coord-beads'},
        'hook': {'merge_check': [str(w / 'home/.agents/skills/jamie-merge-gate/check-verdict')]},
    }
    assert d == want, (path, d)
PY
}
gated "$WORK"/coord-{missing,failed,malformed,old,prerelease,supported,newer}.toml \
    || fail "a coord --version probe outcome changed whether the merge gate renders"
echo "PASS: the merge gate renders whatever coord --version says, or if it cannot run"

# The gate's keys exist from coord 0.3.6, so the pin decides: any later version renders it, anything else
# fails the render rather than install a config without the gate.
pin_render() { # pin_render <name> <pin file content, or - for none>: render against a source copy with that pin
    local src="$WORK/pin-src-$1"
    mkdir -p "$src/dot_config/coord" "$src/dot_config/mise/conf.d"
    cp -R "$HERE/.chezmoitemplates" "$src/"
    cp "$cfg_tmpl" "$src/dot_config/coord/"
    [[ "$2" == - ]] || printf '%s' "$2" >"$src/dot_config/mise/conf.d/coord.toml"
    HOME="$DEST" PATH="$version_bin" "$chezmoi_bin" --source "$src" --config "$WORK/none.toml" \
        --persistent-state "$WORK/state-pin.boltdb" --destination "$DEST" --no-tty \
        --override-data "$config_fixture" execute-template <"$cfg_tmpl" >"$WORK/pin-$1.toml" 2>"$WORK/pin-$1.err"
}
n=0
for pin in 0.3.6 0.3.7 0.3.6+build.5 0.4.0 1.0.0; do
    n=$((n + 1))
    pin_render "ok$n" "$(printf '[tools]\n"github:jkp/coord" = "%s"\n' "$pin")" \
        || fail "the pin $pin failed the render: $(cat "$WORK/pin-ok$n.err")"
    gated "$WORK/pin-ok$n.toml" || fail "the pin $pin did not render the merge gate"
    echo "PASS: the pin $pin renders the merge gate"
done
n=0
for pin in '"0.3.5"' '"0.2.9"' '"0.3.6-rc.1"' '"latest"' '"0.3"' '""' '7' '"v0.3.6"'; do
    n=$((n + 1))
    if pin_render "bad$n" "$(printf '[tools]\n"github:jkp/coord" = %s\n' "$pin")"; then
        fail "the pin $pin rendered: $(cat "$WORK/pin-bad$n.toml")"
    fi
    grep -q 'conf.d/coord.toml' "$WORK/pin-bad$n.err" || fail "the failure for the pin $pin must name the pin file: $(cat "$WORK/pin-bad$n.err")"
    echo "PASS: the pin $pin fails the render"
done
if pin_render absent -; then fail "a missing pin file rendered: $(cat "$WORK/pin-absent.toml")"; fi
grep -q 'conf.d/coord.toml' "$WORK/pin-absent.err" || fail "the failure for a missing pin must name the pin file: $(cat "$WORK/pin-absent.err")"
if pin_render nokey $'[tools]\n"github:jkp/other" = "0.3.6"\n'; then fail "a pin file without coord rendered"; fi
grep -q 'conf.d/coord.toml' "$WORK/pin-nokey.err" || fail "the failure for a pin file without coord must name it: $(cat "$WORK/pin-nokey.err")"
if pin_render garbled '[tools'; then fail "an unparseable pin file rendered"; fi
echo "PASS: a missing, keyless or unparseable pin file fails the render"

for host in tkol orchestra; do
    COORD_VERSION_TEXT='coord 0.3.4' render_config "$host" "{\"chezmoi\":{\"hostname\":\"$host\"}}"
    # The merge-gate tools' tracker file names the same workspace as coord's config, on one line.
    HOME="$DEST" cz --override-data "{\"chezmoi\":{\"hostname\":\"$host\"}}" execute-template \
        <"$HERE/dot_config/jamie-merge-gate/beads-dir.tmpl" >"$WORK/beads-dir-$host"
    python3 - "$WORK/coord-$host.toml" "$WORK/beads-dir-$host" <<'PY'
import pathlib, sys, tomllib
coord = tomllib.loads(pathlib.Path(sys.argv[1]).read_text())["registry"]["beads_dir"]
assert pathlib.Path(sys.argv[2]).read_text() == coord + "\n", (coord, pathlib.Path(sys.argv[2]).read_text())
PY
done
python3 - "$WORK" <<'PY'
import pathlib, sys, tomllib
w = pathlib.Path(sys.argv[1])
for host, beads in (('tkol', '~/Work/personal/coord-beads'), ('orchestra', '~/Development/coord-beads')):
    d = tomllib.loads((w / f'coord-{host}.toml').read_text())
    assert d['registry'] == {'beads_dir': beads}, (host, d)
    assert d['hook']['merge_check'], (host, d)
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
shim_cmd = "c=\"$HOME/.local/share/mise/shims/coord\"; [ -x \"$c\" ] || c=coord; exec \"$c\" hook "
is_coord = lambda cmd: "coord hook " in cmd or shim_cmd in cmd or "r=\"$HOME/.config/coord/run-hook\"; " in cmd
coord = [h for h in hooks if is_coord(h["command"])]
assert len(coord) == 2, coord
bad = [(h["key"], h["trustStatus"], h["currentHash"]) for h in coord if h["trustStatus"] != "trusted"]
assert not bad, bad
foreign = sorted(h["key"].rsplit("/", 1)[1] for h in hooks if not is_coord(h["command"]))
assert foreign == sorted(sys.argv[1].split()), foreign
' "$1"
    }
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:user_prompt_submit:0:0" \
        || fail "Codex doesn't trust the rendered coord hooks"
    # Also verify trust with onFailure = "block" (the live .chezmoidata.yaml setting).
    cp "$WORK/x-block.toml" "$codex_toml"
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:user_prompt_submit:0:0" \
        || fail "Codex doesn't trust the rendered coord hooks with onFailure=block"
    cp "$WORK/x-live.toml" "$codex_toml"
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
    # Over the first wiring (regrouped by Codex, Jamie's hooks after it) and over v0.2.3:
    # coord's two hooks trusted, old UserPromptSubmit hook gone.
    cp "$WORK/x-v1-mine-out.toml" "$codex_toml"
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:pre_tool_use:1:0 hooks.json:user_prompt_submit:0:0 $mine_keys" \
        || fail "coord untrusted after applying over the first wiring"
    cp "$WORK/x-v023-block.toml" "$codex_toml"
    hooks_list | trusted "hooks.json:pre_tool_use:0:0 hooks.json:pre_tool_use:1:0 hooks.json:user_prompt_submit:0:0" \
        || fail "coord untrusted after upgrading over v0.2.3"
else
    echo "SKIP: Codex trust check (needs codex and node)"
fi

# --- e2e: a real coord, through the rendered command strings (needs COORD_BIN) ----
if [[ -n "${COORD_BIN:-}" ]]; then
    beads="$DEST/coord-beads"
    gate_source="$HERE/dot_agents/skills/jamie-merge-gate"
    gate_dest="$DEST/.agents/skills/jamie-merge-gate"
    mkdir -p "$WORK/bin" "$WORK/state/codex-sessions" "$beads/.beads" "$WORK/e2e-payloads" \
        "$DEST/.config/coord" "$gate_dest"
    mkdir -p "$(dirname "$DEST/$pinned_rel")"
    ln -sf "$COORD_BIN" "$DEST/$pinned_rel"
    with_run_hook "$DEST"
    for tool in check-verdict record-verdict init-verdict-store; do
        install -m 755 "$gate_source/executable_$tool" "$gate_dest/$tool"
    done
    cp "$gate_source/rules.md" "$gate_source/verdict_store.py" "$gate_dest/"
    render_config e2e
    mv "$WORK/coord-e2e.toml" "$DEST/.config/coord/config.toml"
    mkdir -p "$DEST/.config/jamie-merge-gate"
    HOME="$DEST" cz --override-data "$config_fixture" execute-template \
        <"$HERE/dot_config/jamie-merge-gate/beads-dir.tmpl" >"$DEST/.config/jamie-merge-gate/beads-dir"
    # The registry guardrails use a fixture JSON store through a deterministic bd stub.
    cat >"$beads/.beads/metadata.json" <<'JSON'
{"project_id":"coord-e2e-test","dolt_database":"coord","dolt_server_host":"127.0.0.1","dolt_server_port":3307}
JSON
    python3 - "$beads/db.json" <<'PY'
import json, sys

def fnv64(s: str) -> int:
    h = 0xcbf29ce484222325
    for b in s.encode('utf-8'):
        h = ((h ^ b) * 0x100000001b3) & 0xffffffffffffffff
    return h

def key_id(kind: str, key: str) -> str:
    return f"coord-ini-{fnv64(f'{kind}:{key}'):016x}"

issues = [
    {
        "id": key_id("main", "alpha"),
        "title": "main: alpha — e2e initiative",
        "description": "",
        "status": "open",
        "assignee": "mcp:e2e-main",
        "labels": ["coord:main"],
        "metadata": {"key": "alpha", "kind": "main"},
    },
    {
        "id": key_id("sub", "alpha/app"),
        "title": "sub: alpha/app — e2e sub-stream",
        "description": "",
        "status": "open",
        "assignee": "mcp:e2e-sub",
        "labels": ["coord:sub"],
        "metadata": {"key": "alpha/app", "kind": "sub", "parent": "alpha"},
    },
]
with open(sys.argv[1], 'w') as f:
    json.dump(issues, f)
PY
    cat >"$WORK/bin/bd" <<'PY'
#!/usr/bin/env python3
import json, os, pathlib, sys

args = sys.argv[1:]
beads_dir = None
rest = []
i = 0
while i < len(args):
    a = args[i]
    if a == "-C":
        beads_dir = args[i + 1]
        i += 2
    elif a == "--actor":
        i += 2
    elif a in ("--json", "--readonly"):
        i += 1
    else:
        rest.append(a)
        i += 1

if not rest:
    sys.exit(2)

sub = rest[0]
if sub == "sql":
    # The merge-gate verdict table, behind the same bd.
    fake = pathlib.Path(sys.argv[0]).resolve().parent / "fake-bd-verdicts"
    os.execv(str(fake), [str(fake)] + sys.argv[1:])
if sub == "version":
    print(json.dumps({"version": "1.3.4"}))
    sys.exit(0)

db = json.loads((pathlib.Path(beads_dir) / "db.json").read_text())

if sub == "show":
    target = rest[1]
    found = [x for x in db if x["id"] == target]
    if not found:
        print(json.dumps({"error": f"no issues found matching {target}"}))
        sys.exit(1)
    print(json.dumps(found))
    sys.exit(0)

if sub == "list":
    assignee = None
    labels_any = None
    label = None
    for a in rest[1:]:
        if a.startswith("--assignee="):
            assignee = a.split("=", 1)[1]
        elif a.startswith("--label-any="):
            labels_any = set(a.split("=", 1)[1].split(","))
        elif a.startswith("--label="):
            label = a.split("=", 1)[1]
    out = []
    for x in db:
        if x.get("status") == "closed":
            continue
        if assignee is not None and x.get("assignee") != assignee:
            continue
        if labels_any is not None and not (labels_any & set(x.get("labels", []))):
            continue
        if label is not None and label not in x.get("labels", []):
            continue
        out.append(x)
    print(json.dumps(out))
    sys.exit(0)

print(json.dumps({"error": f"unsupported stub bd subcommand: {sub}"}))
sys.exit(1)
PY
    chmod +x "$WORK/bin/bd"
    ln -s "$HERE/tests/fixtures/fake-bd-verdicts" "$WORK/bin/fake-bd-verdicts"
    # Codex session records (matching `coord register` state/codex-sessions/<session_id>).
    printf '"mcp:e2e-main"' >"$WORK/state/codex-sessions/e2e-codex-main"
    printf '"mcp:e2e-sub"' >"$WORK/state/codex-sessions/e2e-codex-sub"
    printf '"thread:delegated-task:e2e-child"' >"$WORK/state/codex-sessions/e2e-codex-child"
    printf '"mcp:e2e-free"' >"$WORK/state/codex-sessions/e2e-codex-free"

    run() { # run <claude|codex|antigravity> <event> <payload> [env...]: the rendered command, as the harness runs it
        local cmd
        cmd="$(awk -F'\t' -v h="$1" -v e="$2" '$1 == h && $2 == e { print $3 }' "$WORK/commands")"
        [[ -n "$cmd" ]] || fail "no rendered $1 $2 command"
        local payload="$3"
        shift 3
        # Isolate e2e from any live local nicely daemon on :9448 so host pressure doesn't inject
        # a PreDelegate placement advisory into silence assertions; callers may still override via "$@".
        env -i HOME="$DEST" PATH="$WORK/bin:/usr/bin:/bin" \
            COORD_STATE_DIR="$WORK/state" COORD_PLACEMENT_ADVISORY=0 "$@" sh -c "$cmd" <"$payload"
    }
    assert_deny() { # assert_deny <claude|codex|antigravity> <output> [substring]
        python3 - "$@" <<'PY'
import json, sys
harness, raw = sys.argv[1], sys.argv[2]
needle = sys.argv[3] if len(sys.argv) > 3 else ""
assert raw.strip(), f"expected deny for {harness}, got empty output"
o = json.loads(raw)
if harness == "antigravity":
    assert o.get("decision") == "deny" and o.get("reason"), o
    reason = o["reason"]
else:
    h = o["hookSpecificOutput"]
    assert h.get("permissionDecision") == "deny" and h.get("permissionDecisionReason"), o
    reason = h["permissionDecisionReason"]
if needle:
    assert needle in reason, (needle, reason)
PY
    }

    # --- Existing v0.2 delegate / kill-switch / PostToolUse checks ---
    delegate="$FIX/claude-pre-delegate.json"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=mcp:e2e-coordinator)"
    [[ -z "$out" ]] || fail "top-level Claude delegate spoke: $out"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    assert_deny claude "$out" || fail "Claude delegated child wasn't denied through the rendered hook: $out"
    out="$(run claude PreToolUse "$delegate")"
    [[ -z "$out" ]] || fail "coord spoke outside T3: $out"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child COORD_HOOKS_OFF=1)"
    [[ -z "$out" ]] || fail "COORD_HOOKS_OFF=1 didn't silence coord: $out"
    touch "$DEST/.config/coord/hooks-off"
    out="$(run claude PreToolUse "$delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    [[ -z "$out" ]] || fail "~/.config/coord/hooks-off didn't silence coord: $out"
    rm "$DEST/.config/coord/hooks-off"
    out="$(run codex PreToolUse "$FIX/codex-pre-delegate.json")"
    grep -q 'coord register' <<<"$out" || fail "Codex delegate without coord register wasn't told to run coord register: $out"
    out="$(run claude PostToolUse "$FIX/claude-post-delegate.json" T3CODE_THREAD_ID=mcp:e2e-coordinator)" \
        || fail "Claude delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Claude delegate result printed: $out"
    out="$(run codex PostToolUse "$FIX/codex-post-delegate.json")" || fail "Codex delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Codex delegate result printed: $out"
    agy_delegate="$FIX/antigravity-pre-delegate.json"
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=mcp:e2e-coordinator)"
    [[ -z "$out" ]] || fail "top-level Antigravity delegate spoke: $out"
    out="$(run antigravity PreToolUse "$agy_delegate")"
    [[ -z "$out" ]] || fail "Antigravity coord spoke outside T3: $out"
    for p in "$agy_delegate" "$FIX/antigravity-pre-launch.json"; do
        out="$(run antigravity PreToolUse "$p" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
        assert_deny antigravity "$out" || fail "Antigravity delegated child wasn't denied through the rendered hook ($p): $out"
    done
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child COORD_HOOKS_OFF=1)"
    [[ -z "$out" ]] || fail "COORD_HOOKS_OFF=1 didn't silence Antigravity coord: $out"
    touch "$DEST/.config/coord/hooks-off"
    out="$(run antigravity PreToolUse "$agy_delegate" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    [[ -z "$out" ]] || fail "~/.config/coord/hooks-off didn't silence Antigravity coord: $out"
    rm "$DEST/.config/coord/hooks-off"
    out="$(run antigravity PostToolUse "$FIX/antigravity-post-delegate.json" T3CODE_THREAD_ID=mcp:e2e-coordinator)" \
        || fail "Antigravity delegate result made coord exit non-zero"
    [[ -z "$out" ]] || fail "Antigravity delegate result printed: $out"

    # --- v0.3 guardrails e2e payloads across Claude, Codex, and Antigravity ---
    EP="$WORK/e2e-payloads"
    python3 - "$EP" <<'PY'
import json, pathlib, sys
ep = pathlib.Path(sys.argv[1])
def write(name, obj):
    (ep / name).write_text(json.dumps(obj))

# 1. Plain-title launch
write("claude-plain-launch.json", {
    "hook_event_name": "PreToolUse",
    "tool_name": "mcp__t3-code__t3_thread_launch",
    "tool_input": {"title": "Investigate flaky test", "message": "go"},
})
write("codex-plain-launch.json", {
    "session_id": "e2e-codex-main",
    "turn_id": "turn-1",
    "hook_event_name": "PreToolUse",
    "tool_name": "mcp__t3_code__t3_thread_launch",
    "tool_input": {"title": "Investigate flaky test", "message": "go"},
})
write("agy-plain-launch.json", {
    "hookEventName": "PreToolUse",
    "toolCall": {
        "name": "mcp_t3-code_tool_call",
        "args": {"name": "t3_thread_launch", "arguments": {"title": "Investigate flaky test", "message": "go"}},
    },
})
write("agy-direct-plain-launch.json", {
    "hookEventName": "PreToolUse",
    "toolCall": {
        "name": "mcp_t3_code_direct_t3_thread_launch",
        "args": {"title": "Investigate flaky test", "message": "go"},
    },
})
write("agy-underscore-send-to-other.json", {
    "hookEventName": "PreToolUse",
    "toolCall": {
        "name": "mcp_t3_code_t3_thread_send",
        "args": {"threadId": "mcp:e2e-other", "message": "update"},
    },
})

# 2. AskUserQuestion / ask_question
write("claude-ask.json", {
    "hook_event_name": "PreToolUse",
    "tool_name": "AskUserQuestion",
    "tool_input": {"questions": [{"question": "Proceed?"}]},
})
write("agy-ask.json", {
    "hookEventName": "PreToolUse",
    "toolCall": {"name": "ask_question", "args": {"questions": [{"question": "Proceed?"}]}},
})

# 3 & 4. t3_thread_send (to owner vs other; plus Codex session variants)
for suffix, target in (("to-owner", "mcp:e2e-main"), ("to-other", "mcp:e2e-other")):
    write(f"claude-send-{suffix}.json", {
        "hook_event_name": "PreToolUse",
        "tool_name": "mcp__t3-code__t3_thread_send",
        "tool_input": {"threadId": target, "message": "update"},
    })
    write(f"codex-sub-send-{suffix}.json", {
        "session_id": "e2e-codex-sub",
        "turn_id": "turn-2",
        "hook_event_name": "PreToolUse",
        "tool_name": "mcp__t3_code__t3_thread_send",
        "tool_input": {"threadId": target, "message": "update"},
    })
    write(f"agy-send-{suffix}.json", {
        "hookEventName": "PreToolUse",
        "toolCall": {
            "name": "mcp_t3-code_tool_call",
            "args": {"name": "t3_thread_send", "arguments": {"threadId": target, "message": "update"}},
        },
    })
write("codex-child-send.json", {
    "session_id": "e2e-codex-child",
    "turn_id": "turn-3",
    "hook_event_name": "PreToolUse",
    "tool_name": "mcp__t3_code__t3_thread_send",
    "tool_input": {"threadId": "mcp:e2e-main", "message": "hi"},
})

# 5. t3_thread_organize(action="settle"): self (omitted & explicit) vs other thread
for suffix, args in (
    ("self-omitted", {"action": "settle"}),
    ("self-explicit", {"action": "settle", "threadId": "mcp:e2e-main"}),
    ("other", {"action": "settle", "threadId": "mcp:e2e-other"}),
):
    write(f"claude-settle-{suffix}.json", {
        "hook_event_name": "PreToolUse",
        "tool_name": "mcp__t3-code__t3_thread_organize",
        "tool_input": args,
    })
    write(f"codex-main-settle-{suffix}.json", {
        "session_id": "e2e-codex-main",
        "turn_id": "turn-4",
        "hook_event_name": "PreToolUse",
        "tool_name": "mcp__t3_code__t3_thread_organize",
        "tool_input": args,
    })
    write(f"agy-settle-{suffix}.json", {
        "hookEventName": "PreToolUse",
        "toolCall": {
            "name": "mcp_t3-code_tool_call",
            "args": {"name": "t3_thread_organize", "arguments": args},
        },
    })
write("codex-free-settle-self.json", {
    "session_id": "e2e-codex-free",
    "turn_id": "turn-5",
    "hook_event_name": "PreToolUse",
    "tool_name": "mcp__t3_code__t3_thread_organize",
    "tool_input": {"action": "settle"},
})
PY

    # 1. Plain-title launch denial across Claude, Codex, and Antigravity
    out="$(run claude PreToolUse "$EP/claude-plain-launch.json" T3CODE_THREAD_ID=mcp:e2e-main)"
    assert_deny claude "$out" "structured key" || fail "Claude plain-title launch wasn't denied: $out"
    out="$(run codex PreToolUse "$EP/codex-plain-launch.json")"
    assert_deny codex "$out" "structured key" || fail "Codex plain-title launch wasn't denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-plain-launch.json" T3CODE_THREAD_ID=mcp:e2e-main)"
    assert_deny antigravity "$out" "structured key" || fail "Antigravity plain-title launch wasn't denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-direct-plain-launch.json" T3CODE_THREAD_ID=mcp:e2e-main)"
    assert_deny antigravity "$out" "structured key" || fail "Antigravity direct-prefix plain-title launch wasn't denied: $out"

    # 2. sub: AskUserQuestion / ask_question denial; delegated child & main: pass silently
    out="$(run claude PreToolUse "$EP/claude-ask.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    assert_deny claude "$out" "mcp:e2e-main" || fail "Claude sub: AskUserQuestion wasn't denied naming main owner: $out"
    assert_deny claude "$out" "t3_thread_send" || fail "Claude sub: AskUserQuestion didn't name t3_thread_send: $out"
    out="$(run antigravity PreToolUse "$EP/agy-ask.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    assert_deny antigravity "$out" "mcp:e2e-main" || fail "Antigravity sub: ask_question wasn't denied naming main owner: $out"
    assert_deny antigravity "$out" "t3_thread_send" || fail "Antigravity sub: ask_question didn't name t3_thread_send: $out"
    for tid in thread:delegated-task:e2e-child mcp:e2e-main; do
        out="$(run claude PreToolUse "$EP/claude-ask.json" T3CODE_THREAD_ID="$tid")"
        [[ -z "$out" ]] || fail "Claude AskUserQuestion should pass for $tid: $out"
        out="$(run antigravity PreToolUse "$EP/agy-ask.json" T3CODE_THREAD_ID="$tid")"
        [[ -z "$out" ]] || fail "Antigravity ask_question should pass for $tid: $out"
    done

    # 3. sub: t3_thread_send allowed to main: owner, denied to any other thread
    out="$(run claude PreToolUse "$EP/claude-send-to-owner.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    [[ -z "$out" ]] || fail "Claude sub: send to main owner was denied: $out"
    out="$(run codex PreToolUse "$EP/codex-sub-send-to-owner.json")"
    [[ -z "$out" ]] || fail "Codex sub: send to main owner was denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-send-to-owner.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    [[ -z "$out" ]] || fail "Antigravity sub: send to main owner was denied: $out"

    out="$(run claude PreToolUse "$EP/claude-send-to-other.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    assert_deny claude "$out" "mcp:e2e-main" || fail "Claude sub: send to other thread wasn't denied: $out"
    out="$(run codex PreToolUse "$EP/codex-sub-send-to-other.json")"
    assert_deny codex "$out" "mcp:e2e-main" || fail "Codex sub: send to other thread wasn't denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-send-to-other.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    assert_deny antigravity "$out" "mcp:e2e-main" || fail "Antigravity sub: send to other thread wasn't denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-underscore-send-to-other.json" T3CODE_THREAD_ID=mcp:e2e-sub)"
    assert_deny antigravity "$out" "mcp:e2e-main" || fail "Antigravity underscore-prefix sub: send to other thread wasn't denied: $out"

    # 4. Delegated child t3_thread_send denial across Claude, Codex, and Antigravity
    out="$(run claude PreToolUse "$EP/claude-send-to-owner.json" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    assert_deny claude "$out" "t3_thread_send" || fail "Claude delegated child send wasn't denied: $out"
    out="$(run codex PreToolUse "$EP/codex-child-send.json")"
    assert_deny codex "$out" "t3_thread_send" || fail "Codex delegated child send wasn't denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-send-to-owner.json" T3CODE_THREAD_ID=thread:delegated-task:e2e-child)"
    assert_deny antigravity "$out" "t3_thread_send" || fail "Antigravity delegated child send wasn't denied: $out"

    # 5. Close-on-settle t3_thread_organize denial (self omitted & explicit), pass on other or no open keys
    for suffix in self-omitted self-explicit; do
        out="$(run claude PreToolUse "$EP/claude-settle-$suffix.json" T3CODE_THREAD_ID=mcp:e2e-main)"
        assert_deny claude "$out" "coord close" || fail "Claude settle ($suffix) wasn't denied naming coord close: $out"
        out="$(run codex PreToolUse "$EP/codex-main-settle-$suffix.json")"
        assert_deny codex "$out" "coord close" || fail "Codex settle ($suffix) wasn't denied naming coord close: $out"
        out="$(run antigravity PreToolUse "$EP/agy-settle-$suffix.json" T3CODE_THREAD_ID=mcp:e2e-main)"
        assert_deny antigravity "$out" "coord close" || fail "Antigravity settle ($suffix) wasn't denied naming coord close: $out"
    done
    out="$(run claude PreToolUse "$EP/claude-settle-other.json" T3CODE_THREAD_ID=mcp:e2e-main)"
    [[ -z "$out" ]] || fail "Claude settle targeting another thread was denied: $out"
    out="$(run codex PreToolUse "$EP/codex-main-settle-other.json")"
    [[ -z "$out" ]] || fail "Codex settle targeting another thread was denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-settle-other.json" T3CODE_THREAD_ID=mcp:e2e-main)"
    [[ -z "$out" ]] || fail "Antigravity settle targeting another thread was denied: $out"
    out="$(run claude PreToolUse "$EP/claude-settle-self-omitted.json" T3CODE_THREAD_ID=mcp:e2e-free)"
    [[ -z "$out" ]] || fail "Claude settle with no open keys was denied: $out"
    out="$(run codex PreToolUse "$EP/codex-free-settle-self.json")"
    [[ -z "$out" ]] || fail "Codex settle with no open keys was denied: $out"
    out="$(run antigravity PreToolUse "$EP/agy-settle-self-omitted.json" T3CODE_THREAD_ID=mcp:e2e-free)"
    [[ -z "$out" ]] || fail "Antigravity settle with no open keys was denied: $out"

    # The same PR/head must be denied without a verdict and admitted with one.
    merge_head=0123456789abcdef0123456789abcdef01234567
    python3 - "$EP" "$merge_head" "$DEST" <<'PY'
import json, pathlib, sys

payloads = pathlib.Path(sys.argv[1])
merge = {
    "hook_event_name": "PreToolUse",
    "tool_name": "mcp__t3-code__pull_request_merge",
    "cwd": sys.argv[3],
    "tool_input": {"repository": "example/repo", "number": 42, "expectedHeadSha": sys.argv[2], "auto": False},
}
(payloads / "claude-pre-merge.json").write_text(json.dumps(merge))
auto = dict(merge, tool_input=dict(merge["tool_input"], auto=True))
(payloads / "claude-pre-auto-merge.json").write_text(json.dumps(auto))
merged = dict(merge, hook_event_name="PostToolUse", tool_response=json.dumps({
    "state": "merged", "repository": "example/repo", "number": 42,
    "url": "https://github.com/example/repo/pull/42",
}))
(payloads / "claude-post-merge.json").write_text(json.dumps(merged))
PY
    merge_env=(T3CODE_THREAD_ID=mcp:e2e-main)
    gate() { # gate <tool> [args...]: a merge-gate tool as an agent on this host runs it
        local tool="$1"
        shift
        env -i HOME="$DEST" PATH="$WORK/bin:/usr/bin:/bin" "$gate_dest/$tool" "$@"
    }
    gate init-verdict-store >/dev/null || fail "init-verdict-store failed against coord's rendered config"
    out="$(run claude PreToolUse "$EP/claude-pre-merge.json" "${merge_env[@]}")"
    assert_deny claude "$out" "No verdict section for example/repo#42 at $merge_head" \
        || fail "merge without a verdict did not return the checker's diagnostic: $out"
    echo "PASS: rendered merge hook denies a missing verdict and relays the checker diagnostic"

    gate record-verdict --repo example/repo >/dev/null <<EOF || fail "record-verdict failed against coord's rendered config"
## example/repo#42
- Head: $merge_head
- Tier: low
- Worst credible failure: A broken config prevents startup.
- Detection / recovery: The smoke test checks startup.
- Verification budget: Two files and one smoke test.
- Scope-growth trigger: Any change outside the startup script.
- Rollback: Revert the commit and reapply the config.
- Never-auto classes: clear (no secrets, contracts, or production change)
- Rules: R2 PASS (the existing config remains valid). R3 PASS (only the requested startup script changes).
  - R4: n/a — the script reads no credentials.
  - R5: Pass — startup defaults remain the same.
  - R6: N/A — the PR makes no performance claim.
  - R7: PASS — the existing review routing still applies.
- Verdict: **PASS**
EOF
    out="$(run claude PreToolUse "$EP/claude-pre-merge.json" "${merge_env[@]}")"
    [[ -z "$out" ]] || fail "merge with a complete verdict was denied: $out"
    echo "PASS: rendered merge hook allows the same PR and head with a complete verdict"
    out="$(run claude PreToolUse "$EP/claude-pre-auto-merge.json" "${merge_env[@]}")"
    assert_deny claude "$out" "auto: false" || fail "auto-merge was not denied: $out"
    echo "PASS: rendered merge hook denies auto-merge even with a complete verdict"

    # A coord older than its pin doesn't know a key the pin-driven render emits (run `mise install` before
    # `chezmoi apply`). Simulate that skew with a key this coord doesn't know: the same merge, verdict and all,
    # must be refused visibly with a reason naming the file and the key to fix, never allowed quietly.
    cp "$DEST/.config/coord/config.toml" "$WORK/coord-config.good"
    newer_key=key_from_a_newer_coord
    printf '%s = 1\n' "$newer_key" >>"$DEST/.config/coord/config.toml" # the last table is [hook]
    out="$(run claude PreToolUse "$EP/claude-pre-merge.json" "${merge_env[@]}")"
    cp "$WORK/coord-config.good" "$DEST/.config/coord/config.toml"
    { assert_deny claude "$out" ".config/coord/config.toml" && assert_deny claude "$out" "$newer_key"; } \
        || fail "a coord that rejects its config did not refuse the merge naming the config and the key: $out"
    echo "PASS: a coord that rejects the rendered config refuses the merge and names the config and the key"

    # The checkpoint writer is detached. With no project tracker it journals the checkpoint text.
    out="$(run claude PostToolUse "$EP/claude-post-merge.json" "${merge_env[@]}" GIT_CEILING_DIRECTORIES="$WORK")"
    [[ -z "$out" ]] || fail "merged PR hook printed: $out"
    python3 - "$WORK/state/journal.ndjson" "$merge_head" <<'PY'
import json, pathlib, sys, time

journal = pathlib.Path(sys.argv[1])
deadline = time.monotonic() + 10
while time.monotonic() < deadline:
    entries = [json.loads(line) for line in journal.read_text().splitlines()]
    for entry in entries:
        if entry["event"] == "record_checkpoint_failed" and entry.get("thread") == "mcp:e2e-main":
            assert entry["key"] == "alpha", entry
            assert entry["text"] == (
                f"merged example/repo#42 at {sys.argv[2][:12]} (https://github.com/example/repo/pull/42)"
            ), entry
            assert entry["error"], entry
            sys.exit(0)
    time.sleep(0.05)
raise SystemExit(f"FAIL: merge checkpoint was not journaled: {journal.read_text()}")
PY
    echo "PASS: rendered post-merge hook attempts a checkpoint for the confirmed merge"

    echo "PASS: e2e through the rendered commands with $COORD_BIN"
else
    echo "SKIP: e2e with a real coord (set COORD_BIN)"
fi

echo "PASS: coord hooks render idempotently, keep foreign hooks, honour kill switches & mise shim; Codex trust matches"
