#!/bin/bash
# coord (jkp/coord) ships through chezmoi: the binary pin, its config, and the hook entries in Claude's
# settings.json, Codex's config.toml (with their trust), and Antigravity's hooks.json.
# Renders only into a temp destination; never touches the real home.
#
#   ./tests/coord-hooks.sh                            # render, upgrade, rollback, fallback and matcher tests
#   COORD_BIN=/path/to/coord ./tests/coord-hooks.sh   # plus: the rendered config loads in that coord
# The Codex trust check runs when `codex` and `node` are installed; the upgrade and rollback checks when
# git has the last v1 commit.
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
# The last commit with the v1 wiring: what applying v2 over a live host replaces, and what a rollback applies.
V1=f08a277
v1_src="$WORK/v1"
if git -C "$HERE" cat-file -e "$V1^{commit}" 2>/dev/null; then
    mkdir "$v1_src" && git -C "$HERE" archive "$V1" | tar -x -C "$v1_src"
else
    v1_src=
    echo "SKIP: v1 upgrade and rollback (this clone lacks $V1)"
fi

# Synthetic home directories for credentials-based [store] tests; never touch the real home.
store_home="$WORK/store-home"
nostore_home="$WORK/nostore-home"
mkdir -p "$store_home/.config/beads" "$nostore_home"
printf '# comment before header\n\n[198.51.100.10:3307]\npassword=super-secret-do-not-leak\n\n[198.51.100.20:3309]\npassword=second-secret-do-not-leak\n' \
    >"$store_home/.config/beads/credentials"
chmod 600 "$store_home/.config/beads/credentials"
override_data() { # override_data <on|off|nostore> [onFailureBlock] [hostname] [homeDir]; $COORD_STORE: coord.store JSON;
    # $COORD_MISE_DATA: this host's coord.miseDataDir, as a JSON string
    local hosts='{}'
    local host="${3:-testhost}"
    local home_dir="${4:-$store_home}"
    local mise_data=""
    [[ "$1" == on ]] && hosts="{\"$host\":true}"
    [[ "$1" == nostore ]] && hosts="{\"$host\":false}"
    # Built here, not inside ${COORD_MISE_DATA:+...}: there the JSON's closing } must be escaped as \}, and macOS's
    # bash 3.2 keeps that backslash, which breaks the JSON.
    [[ -n "${COORD_MISE_DATA:-}" ]] && mise_data=",\"miseDataDir\":{\"$host\":$COORD_MISE_DATA}"
    printf '{"chezmoi":{"hostname":"%s","os":"darwin","homeDir":"%s"},"coord":{"hosts":%s,"onFailureBlock":%s%s%s}}' \
        "$host" "$home_dir" "$hosts" "${2:-false}" "${COORD_STORE:+,\"store\":$COORD_STORE}" "$mise_data"
}
render() { # render <on|off|nostore> <template, relative to the source> [onFailureBlock] [source] [hostname] [homeDir] < input
    local src="${4:-$HERE}"
    local host="${5:-testhost}"
    local home_dir="${6:-$store_home}"
    local tpl="$2"
    [[ -e "$src/$tpl" ]] || tpl="${tpl/#private_dot_t3\//dot_t3/}" # v1 predates the private_dot_t3 rename
    "$chezmoi_bin" --source "$src" --config "$WORK/none.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$DEST" --no-tty --override-data "$(override_data "$1" "${3:-false}" "$host" "$home_dir")" \
        execute-template --with-stdin "$(cat "$src/$tpl")"
}
claude=dot_claude/modify_private_settings.json
codex=dot_codex/modify_private_config.toml
antigravity=private_dot_t3/private_userdata/private_providers/private_antigravity/private_ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config/modify_private_hooks.json
codex_toml="$DEST/.codex/config.toml"

# --- Each harness: idempotent, foreign entries kept, host off leaves what a host never on has --------------
for h in "claude $claude c- claude-settings.json" "codex $codex x- codex-config.toml" \
    "antigravity $antigravity a- antigravity-hooks.json"; do
    read -r name tpl p fixture <<<"$h"
    render on "$tpl" <"$FIX/$fixture" >"$WORK/${p}on"
    render on "$tpl" true <"$FIX/$fixture" >"$WORK/${p}block"
    render on "$tpl" <"$WORK/${p}on" >"$WORK/${p}again"
    cmp -s "$WORK/${p}on" "$WORK/${p}again" || fail "$name coord hooks don't re-render idempotently"
    render off "$tpl" <"$FIX/$fixture" >"$WORK/${p}never"
    render off "$tpl" <"$WORK/${p}on" >"$WORK/${p}off"
    render off "$tpl" true <"$WORK/${p}block" >"$WORK/${p}off-block"
    for off in off off-block; do
        python3 - "$WORK/${p}never" "$WORK/${p}$off" "$name" <<'PY' || fail "$name host off didn't leave what a host never on has ($off)"
import json, sys
a, b, name = open(sys.argv[1]).read(), open(sys.argv[2]).read(), sys.argv[3]
# Codex is kept byte for byte; the JSON files are rewritten, so they compare as data.
assert a == b if name == 'codex' else json.loads(a) == json.loads(b)
PY
    done
    # Over the v1 wiring a host has today, v2 leaves exactly a fresh render; a rollback leaves exactly v1.
    if [[ -n "$v1_src" ]]; then
        for block in false true; do
            render on "$tpl" "$block" "$v1_src" <"$FIX/$fixture" >"$WORK/${p}v1"
            render on "$tpl" "$block" <"$FIX/$fixture" >"$WORK/${p}fresh"
            render on "$tpl" "$block" <"$WORK/${p}v1" >"$WORK/${p}up"
            cmp -s "$WORK/${p}fresh" "$WORK/${p}up" || fail "$name: applying v2 over v1 left v1 behind: $(diff "$WORK/${p}fresh" "$WORK/${p}up")"
            if [[ "$name" == codex ]]; then
                # v1's Codex template predates coord's Stop group, so it refuses rather than leave the group
                # untracked; deleting that group and its trust table is the manual step before a rollback.
                ! render on "$tpl" "$block" "$v1_src" <"$WORK/${p}up" >/dev/null 2>&1 \
                    || fail "codex: rolling back to v1 kept coord's Stop group instead of refusing"
                python3 - "$WORK/${p}up" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s, groups = re.subn(r"\n\[\[hooks\.Stop\]\]\n\n\[\[hooks\.Stop\.hooks\]\]\n(?:[A-Za-z_]+ = [^\n]*\n)*", "", s)
s, tables = re.subn(r'\n\[hooks\.state\."[^"\n]*/config\.toml:stop:0:0"\]\n(?:[^\[\n][^\n]*\n)*', "", s)
assert (groups, tables) == (1, 1), (groups, tables)
open(p, 'w').write(s)
PY
            fi
            render on "$tpl" "$block" "$v1_src" <"$WORK/${p}up" >"$WORK/${p}back"
            cmp -s "$WORK/${p}v1" "$WORK/${p}back" || fail "$name: rolling back to v1 left v2 behind: $(diff "$WORK/${p}v1" "$WORK/${p}back")"
        done
    fi
done
echo "PASS: hook entries re-render idempotently, keep foreign entries, and leave cleanly"
[[ -z "$v1_src" ]] || echo "PASS: v2 replaces the v1 wiring, and a rollback to v1 replaces v2"

# Codex trusts coord's hooks by hash (codex-rs hooks discovery hook_hash): sha256 of the sorted, compact JSON
# of the event label, the matcher and the handler. Only PreToolUse carries onFailure, and only when asked.
python3 - "$WORK" "$codex_toml" <<'PY' || fail "Codex trust doesn't match the rendered coord hooks"
import hashlib, json, pathlib, sys, tomllib
w, cfg = pathlib.Path(sys.argv[1]), sys.argv[2]
for name, block in (('x-on', False), ('x-block', True)):
    d = tomllib.loads((w / name).read_text())
    for event, label in (('PreToolUse', 'pre_tool_use'), ('PostToolUse', 'post_tool_use'), ('Stop', 'stop')):
        [g] = [g for g in d['hooks'][event] if 'coord hook ' in g['hooks'][0]['command']]
        [h] = g['hooks']
        assert ('onFailure' in h) == (block and event == 'PreToolUse'), (name, h)
        ident = {'event_name': label, 'hooks': [{'async': False, **h}]} | ({'matcher': g['matcher']} if 'matcher' in g else {})
        want = 'sha256:' + hashlib.sha256(json.dumps(ident, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
        assert d['hooks']['state'][f'{cfg}:{label}:0:0']['trusted_hash'] == want, (name, event)
PY
if command -v codex >/dev/null && command -v node >/dev/null; then
    mkdir -p "$DEST/.codex" "$WORK/proj"
    cp "$FIX/codex-hooks.json" "$DEST/.codex/hooks.json"
    for variant in x-on x-block; do
        cp "$WORK/$variant" "$codex_toml"
        CODEX_HOME="$DEST/.codex" node "$HERE/tests/codex-hooks-list.mjs" "$WORK/proj" | python3 -c '
import json, sys, tomllib
rendered = tomllib.load(open(sys.argv[1], "rb"))["hooks"]
want = sum("coord hook " in g["hooks"][0]["command"] for gs in rendered.values() if isinstance(gs, list) for g in gs)
coord = [h for h in json.load(sys.stdin) if "coord hook " in h["command"]]
assert want and len(coord) == want and all(h["trustStatus"] == "trusted" for h in coord), (want, coord)
' "$WORK/$variant" || fail "Codex itself doesn't trust the rendered coord hooks ($variant)"
    done
    echo "PASS: Codex trusts the rendered coord hooks"
else
    echo "SKIP: Codex trust check (needs codex and node)"
fi

# --- Matchers: which tool calls reach coord, as each harness picks them -----------------------------------
# Claude reads a matcher of [A-Za-z0-9_,\- |] as an exact tool list; Codex and Antigravity use anchored regexes.
python3 - "$WORK" <<'PY' || fail "a matcher sends the wrong tool calls to coord"
import json, pathlib, re, sys, tomllib
w = pathlib.Path(sys.argv[1])
hooks = {
    'claude': json.loads((w / 'c-on').read_text())['hooks'],
    'codex': tomllib.loads((w / 'x-on').read_text())['hooks'],
    'antigravity': json.loads((w / 'a-on').read_text())['coord'],
}
def hits(harness, event, tool):
    n = 0
    for g in hooks[harness].get(event, []):
        m = g.get('matcher')
        if not any('coord hook ' in h['command'] for h in g['hooks']):
            continue
        if harness == 'claude' and re.fullmatch(r'[A-Za-z0-9_,\- |]+', m):
            n += tool in m.split('|')
        else:
            n += bool(re.fullmatch(m, tool))
    return n
pre = ['delegate_task', 't3_thread_launch', 't3_thread_organize', 'create_threads', 'pull_request_merge']
post = ['t3_thread_launch', 'pull_request_merge', 'set_issue_state']
never = ['t3_thread_send', 'task_status', 't3_thread_read', 't3_thread_launch_extra']
names = {
    'claude': [lambda t: f'mcp__t3-code__{t}'],
    'codex': [lambda t: f'mcp__t3_code__{t}', lambda t: f'mcp__t3_code_direct__{t}'],
    'antigravity': [lambda t, p=p: p + t for p in ('mcp_t3-code_', 'mcp_t3_code_', 'mcp_t3_code_direct_')],
}
asks = {'claude': ['AskUserQuestion'], 'codex': [], 'antigravity': ['ask_question']}
bad = []
for harness, forms in names.items():
    for form in forms:
        extra_pre = ['tool_call'] if harness == 'antigravity' else []
        for tool in pre + post + never + ['tool_call']:
            for event, want in (('PreToolUse', tool in pre + extra_pre), ('PostToolUse', tool in post + extra_pre)):
                if hits(harness, event, form(tool)) != want:
                    bad.append((harness, event, form(tool), want))
    for tool in asks[harness] + ['Bash', 'AskUserQuestionExtra']:
        want = tool in asks[harness]
        for event in ('PreToolUse', 'PostToolUse'):
            if hits(harness, event, tool) != want:
                bad.append((harness, event, tool, want))
assert not bad, bad
PY
echo "PASS: each harness sends coord exactly the launch, merge, organize, delegate and question calls, and the answers to those questions"

# --- The rendered commands: kill switches, the pinned coord, and the fallback without it ------------------
hook_commands() { # hook_commands [prefix]: "<harness>\t<event>\t<command>" from the renders $WORK/<prefix>{c,x,a}-on
    python3 - "$WORK" "${1:-}" <<'PY'
import json, pathlib, sys, tomllib
w, pre = pathlib.Path(sys.argv[1]), sys.argv[2]
for harness, hooks in (('claude', json.loads((w / f'{pre}c-on').read_text())['hooks']),
                       ('codex', tomllib.loads((w / f'{pre}x-on').read_text())['hooks']),
                       ('antigravity', json.loads((w / f'{pre}a-on').read_text())['coord'])):
    for event, groups in hooks.items():
        for g in groups if isinstance(groups, list) else []:
            for h in g['hooks']:
                if 'coord hook ' in h['command']:
                    print(f"{harness}\t{event}\t{h['command']}")
PY
}
hook_commands >"$WORK/commands"
# Each harness hands coord the events it acts on, once each: Stop is the worker hand-back gate (Antigravity has none).
[[ "$(cut -f1,2 "$WORK/commands" | sort | paste -sd' ')" == "$(printf '%s\t%s\n' antigravity PostToolUse antigravity PreToolUse \
    claude PostToolUse claude PreToolUse claude Stop codex PostToolUse codex PreToolUse codex Stop | paste -sd' ')" ]] \
    || fail "coord hooks per harness and event are wrong: $(cut -f1,2 "$WORK/commands")"
PIN="$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["tools"]["github:jkp/coord"])' \
    "$HERE/dot_config/mise/conf.d/coord.toml")"
pinned="$WORK/on-home/.local/share/mise/installs/github-jkp-coord/$PIN/coord"
mkdir -p "$(dirname "$pinned")" "$WORK/off-home/.config/coord" "$WORK/bare-home"
touch "$WORK/off-home/.config/coord/hooks-off"
printf '#!/bin/sh\nprintf "pinned:%%s\\n" "$*" >>"%s"\ncat >>"%s"\n' "$WORK/stub.log" "$WORK/stub.log" >"$pinned"
chmod +x "$pinned"
merge='{"tool_name":"mcp__t3-code__pull_request_merge","tool_input":{"number":1}}'
other='{"tool_name":"mcp__t3-code__delegate_task","tool_input":{"task":"x"}}'
run() { # run <home> <command> <payload> [env...]: the hook as the harness runs it; sets rc, out and err
    local home="$1" command="$2" payload="$3"; shift 3
    : >"$WORK/stub.log"
    rc=0
    out="$(printf '%s' "$payload" | env -u COORD_HOOKS_OFF HOME="$home" "$@" sh -c "$command" 2>"$WORK/err")" || rc=$?
    err="$(cat "$WORK/err")"
}
while IFS=$'\t' read -r harness event command; do
    for off in "$WORK/off-home" "$WORK/on-home COORD_HOOKS_OFF=1"; do
        read -r home env <<<"$off"
        # shellcheck disable=SC2086 # env is one VAR=value word or none
        run "$home" "$command" "$merge" $env
        [[ $rc -eq 0 && -z "$out$err" && ! -s "$WORK/stub.log" ]] || fail "$harness $event switched off still acted: rc=$rc $out $err"
        # Switched off, the hook still reads a payload bigger than the pipe buffer, or the harness gets a broken pipe.
        # shellcheck disable=SC2086
        head -c 1000000 /dev/zero | env -u COORD_HOOKS_OFF HOME="$home" $env sh -c "$command" \
            || fail "$harness $event switched off leaves the harness a broken pipe"
    done
    run "$WORK/on-home" "$command" "$merge"
    [[ $rc -eq 0 && "$(cat "$WORK/stub.log")" == "pinned:hook $event"$'\n'"$merge" ]] \
        || fail "$harness $event didn't hand the pinned coord its payload: $(cat "$WORK/stub.log")"
    run "$WORK/bare-home" "$command" "$other"
    [[ $rc -eq 0 && -z "$out$err" ]] || fail "$harness $event without coord didn't pass a delegation: rc=$rc $out $err"
    for payload in "$merge" "${merge/pull_request_merge/t3_thread_launch}" '{"toolCall":{"name":"mcp_t3-code_tool_call","args":{"name":"create_threads"}}}'; do
        run "$WORK/bare-home" "$command" "$payload"
        if [[ "$event" != PreToolUse ]]; then
            [[ $rc -eq 0 && -z "$out$err" ]] || fail "$harness $event without coord didn't pass: rc=$rc $out $err"
        elif [[ "$harness" == antigravity ]]; then
            [[ $rc -eq 0 && "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["decision"])' "$out")" == deny ]] \
                || fail "antigravity without coord didn't deny $payload: rc=$rc $out"
        else
            [[ $rc -eq 2 && -z "$out" && -n "$err" ]] || fail "$harness without coord didn't block $payload: rc=$rc $out $err"
        fi
    done
    # A launch or merge payload bigger than the pipe buffer is read in full before the deny, on any number of lines.
    { printf '{"tool_name":"mcp__t3-code__t3_thread_launch",\n"x":"'; head -c 1000000 /dev/zero | tr '\0' a; printf '"}\n'; } |
        env -u COORD_HOOKS_OFF HOME="$WORK/bare-home" sh -c "$command" >/dev/null 2>&1 || [[ $? -eq 2 ]] \
        || fail "$harness $event without coord leaves the harness a broken pipe"
done <"$WORK/commands"
echo "PASS: the hooks run the pinned coord, honour both kill switches, and without coord deny only launches and merges"

# --- The gh shim mise's [wrappers.gh] runs: coord gh, or without coord, deny merges and pass the rest -------
render on dot_local/share/coord/shims/executable_gh.tmpl </dev/null >"$WORK/gh-shim"
chmod +x "$WORK/gh-shim"
mkdir -p "$WORK/real-gh"
printf '#!/bin/sh\nprintf "real-gh:%%s\\n" "$*" >>"%s"\n' "$WORK/stub.log" >"$WORK/real-gh/gh"
chmod +x "$WORK/real-gh/gh"
gh_shim() { # gh_shim <home> <gh arguments...>: the shim as mise runs it, with the real gh on PATH; sets rc and err
    local home="$1"; shift
    : >"$WORK/stub.log"
    rc=0
    env HOME="$home" PATH="$WORK/real-gh:$PATH" "$WORK/gh-shim" "$@" </dev/null 2>"$WORK/err" || rc=$?
    err="$(cat "$WORK/err")"
}
gh_shim "$WORK/on-home" --repo o/n pr merge 7 --squash
[[ $rc -eq 0 && "$(head -1 "$WORK/stub.log")" == "pinned:gh -- --repo o/n pr merge 7 --squash" ]] \
    || fail "the gh shim didn't hand the pinned coord its arguments: $(cat "$WORK/stub.log")"
for args in "pr merge 7 --squash" "--repo o/n pr merge 7" "api -X PUT repos/o/n/pulls/7/merge" \
    "api graphql -f query=mutation{mergePullRequest(input:{})}" \
    "api graphql -f query=mutation{enablePullRequestAutoMerge(input:{})}"; do
    # shellcheck disable=SC2086 # the words are gh's arguments
    gh_shim "$WORK/bare-home" $args
    [[ $rc -ne 0 && -n "$err" && ! -s "$WORK/stub.log" ]] || fail "the gh shim without coord let 'gh $args' through"
done
for args in "pr view 7" "pr list --state merged" "api repos/o/n/pulls/7"; do
    # shellcheck disable=SC2086
    gh_shim "$WORK/bare-home" $args
    [[ $rc -eq 0 && "$(cat "$WORK/stub.log")" == "real-gh:$args" ]] || fail "the gh shim without coord didn't pass 'gh $args' to gh"
done
echo "PASS: the gh shim runs the pinned coord, and without it denies only merges"

# --- Which hosts get coord, and the config each one gets ---------------------------------------------------
managed() { "$chezmoi_bin" --source "$HERE" --config "$WORK/none.toml" --destination "$DEST" --override-data \
    "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" managed --include files --exclude encrypted </dev/null; }
hosts="$(sed -n '/^coord:/,/^[^ ]/{/^  hosts:/,/^  [^ ]/s/^    \([A-Za-z0-9.-]*\):.*/\1/p;}' "$HERE/.chezmoidata.yaml")"
[[ -n "$hosts" ]] || fail "no coord hosts in .chezmoidata.yaml"
for host in $hosts; do
    for os in darwin linux; do
        m="$(managed "$os" "$host")"
        for f in .config/coord/config.toml .config/mise/conf.d/coord.toml .config/mise/conf.d/review-workflow.toml .config/mise/tasks/fleet-status \
            .local/share/coord/shims/gh; do
            grep -qx "$f" <<<"$m" || fail "$os $host doesn't get $f"
        done
    done
done
for machine in "darwin agatas-mac" "linux some-box"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if managed $machine | grep -E '^(\.config/(coord/|mise/(conf\.d/(coord|review-workflow)|tasks/fleet-status))|\.local/share/coord|\.t3/)'; then fail "$machine gets coord"; fi
done
cfg=dot_config/coord/config.toml.tmpl
render on "$cfg" </dev/null >"$WORK/config-store.toml" || fail "a store host's coord config didn't render"
render on "$cfg" false "$HERE" "worker-dev-01" "$store_home" </dev/null >"$WORK/config-hyphen.toml" \
    || fail "a hyphenated host's coord config didn't render"
port_home="$WORK/port-home"
mkdir -p "$port_home/.config/beads"
printf '[198.51.100.10:3308]\npassword=port-secret-do-not-leak\n' >"$port_home/.config/beads/credentials"
chmod 600 "$port_home/.config/beads/credentials"
render on "$cfg" false "$HERE" "worker-dev-01" "$port_home" </dev/null >"$WORK/config-port.toml" \
    || fail "a custom-port host's coord config didn't render"
render nostore "$cfg" false "$HERE" "testhost" "$store_home" </dev/null >"$WORK/config-nostore.toml" \
    || fail "a no-store host with credentials on disk didn't render"
render nostore "$cfg" false "$HERE" "testhost" "$nostore_home" </dev/null >"$WORK/config-nostore-absent.toml" \
    || fail "a no-store host without credentials didn't render"
cmp -s "$WORK/config-nostore.toml" "$WORK/config-nostore-absent.toml" \
    || fail "no-store host output differed depending on whether credentials existed"
python3 - "$WORK" <<'PY' || fail "[store] doesn't follow ~/.config/beads/credentials or hostname rules"
import pathlib, sys, tomllib
w = pathlib.Path(sys.argv[1])
for name in ('config-store.toml', 'config-hyphen.toml', 'config-port.toml'):
    raw = (w / name).read_text()
    assert 'secret' not in raw and 'password' not in raw, f'credentials leaked into {name}'
plain = tomllib.loads((w / 'config-store.toml').read_text())['store']
assert plain['host'] == '198.51.100.10' and plain['user'] == 'testhost', plain
hyphen = tomllib.loads((w / 'config-hyphen.toml').read_text())['store']
assert hyphen['host'] == '198.51.100.10' and hyphen['user'] == 'worker_dev_01', hyphen
custom_port = tomllib.loads((w / 'config-port.toml').read_text())['store']
assert custom_port['host'] == '198.51.100.10' and custom_port['port'] == 3308 and custom_port['user'] == 'worker_dev_01', custom_port
nostore = tomllib.loads((w / 'config-nostore.toml').read_text())
assert 'store' not in nostore, nostore
for name in ('config-store.toml', 'config-hyphen.toml', 'config-port.toml', 'config-nostore.toml'):
    d = tomllib.loads((w / name).read_text())
    d.pop('store', None)
    assert d == nostore, (name, d)
PY
if render on "$cfg" false "$HERE" "testhost" "$nostore_home" </dev/null >/dev/null 2>"$WORK/missing-cred.err"; then
    fail "a declared store host without ~/.config/beads/credentials rendered a config"
fi
grep -q 'coord:.*credentials' "$WORK/missing-cred.err" \
    || fail "missing-credentials failure must report the coord credentials check: $(cat "$WORK/missing-cred.err")"
bad_idx=0
for bad_cred in \
    $'password=leaked-secret\n' \
    $'[198.51.100.10:70000]\npassword=leaked-secret\n'; do
    bad_idx=$((bad_idx + 1))
    bad_home="$WORK/bad-home-$bad_idx"
    mkdir -p "$bad_home/.config/beads"
    printf '%s' "$bad_cred" >"$bad_home/.config/beads/credentials"
    if render on "$cfg" false "$HERE" "testhost" "$bad_home" </dev/null >/dev/null 2>"$WORK/bad-$bad_idx.err"; then
        fail "malformed credentials case #$bad_idx rendered a config"
    fi
    grep -q 'coord:.*credentials' "$WORK/bad-$bad_idx.err" \
        || fail "malformed credentials case #$bad_idx must report the coord credentials check: $(cat "$WORK/bad-$bad_idx.err")"
    if grep -q 'leaked-secret' "$WORK/bad-$bad_idx.err"; then
        fail "malformed credentials case #$bad_idx leaked password into error output"
    fi
done
echo "PASS: every coord host gets coord, others don't, and [store] fails closed on store hosts and is omitted on no-store hosts"

# coord.store in the data overrides each part of [store]: a renamed host keeps its old store user, the store moves
# to another address, port and database, and the password comes from another file. The default credentials file
# and its first section are decoys: nothing may fall back to them.
moved_home="$WORK/moved-home"
mkdir -p "$moved_home/.config/beads" "$moved_home/vault"
cp "$store_home/.config/beads/credentials" "$moved_home/.config/beads/credentials"
printf '[198.51.100.10:3307]\npassword=decoy-secret-do-not-leak\n\n[203.0.113.5:3310]\npassword=moved-secret-do-not-leak\n' \
    >"$moved_home/vault/coord.ini"
chmod 600 "$moved_home/vault/coord.ini"
moved='{"host":"203.0.113.5","port":3310,"database":"coord_lab","credentials":"vault/coord.ini","users":{"worker-dev-02":"worker_dev_01"}}'
COORD_STORE="$moved" render on "$cfg" false "$HERE" "worker-dev-02" "$moved_home" </dev/null >"$WORK/config-moved.toml" \
    || fail "a host with coord.store overrides didn't render"
COORD_STORE="${moved/vault\/coord.ini/$moved_home/vault/coord.ini}" render on "$cfg" false "$HERE" "worker-dev-02" "$moved_home" \
    </dev/null >"$WORK/config-moved-abs.toml" || fail "an absolute coord.store.credentials didn't render"
COORD_STORE='{"users":{"other-host":"someone"}}' render on "$cfg" false "$HERE" "worker-dev-02" "$store_home" \
    </dev/null >"$WORK/config-other-user.toml" || fail "another host's coord.store.users entry broke the render"
COORD_STORE="$moved" render nostore "$cfg" false "$HERE" "testhost" "$nostore_home" </dev/null >"$WORK/config-moved-nostore.toml" \
    || fail "coord.store made a no-store host fail to render"
cmp -s "$WORK/config-moved-nostore.toml" "$WORK/config-nostore-absent.toml" \
    || fail "coord.store changed a no-store host's config"
python3 - "$WORK" "$moved_home" <<'PY' || fail "[store] doesn't follow coord.store"
import pathlib, sys, tomllib
w, home = pathlib.Path(sys.argv[1]), sys.argv[2]
moved = tomllib.loads((w / 'config-moved.toml').read_text())['store']
assert moved == {'host': '203.0.113.5', 'port': 3310, 'user': 'worker_dev_01', 'database': 'coord_lab',
                 'credentials': '~/vault/coord.ini'}, moved
absolute = tomllib.loads((w / 'config-moved-abs.toml').read_text())['store']
assert absolute == dict(moved, credentials=f'{home}/vault/coord.ini'), absolute
other = tomllib.loads((w / 'config-other-user.toml').read_text())['store']
assert other['user'] == 'worker_dev_02' and other['host'] == '198.51.100.10', other
for name in ('config-moved.toml', 'config-moved-abs.toml'):
    assert 'secret' not in (w / name).read_text(), f'credentials leaked into {name}'
PY
store_fail() { # store_fail <case> <coord.store JSON> <homeDir> <stderr pattern>: the render must fail and name the cause
    if COORD_STORE="$2" render on "$cfg" false "$HERE" "worker-dev-02" "$3" </dev/null >/dev/null 2>"$WORK/store-$1.err"; then
        fail "coord.store case '$1' rendered a config"
    fi
    grep -q "coord:.*$4" "$WORK/store-$1.err" || fail "coord.store case '$1' must report $4: $(cat "$WORK/store-$1.err")"
    if grep -q 'secret' "$WORK/store-$1.err"; then fail "coord.store case '$1' leaked a secret into its error"; fi
}
# The moved store's address isn't in the default credentials file: the render must not quietly use its first section.
store_fail no-section '{"host":"203.0.113.5","port":3310}' "$store_home" 'no \[203.0.113.5:3310\]'
store_fail no-section-port '{"host":"198.51.100.10","port":3311}' "$store_home" 'no \[198.51.100.10:3311\]'
# A named credentials file that is missing fails even when the default one exists.
store_fail missing-file '{"credentials":"vault/coord.ini"}' "$store_home" 'vault/coord.ini is missing'
store_fail port-alone '{"port":3310}' "$moved_home" 'coord.store.port needs coord.store.host'
store_fail secret-key '{"password":"data-secret-do-not-leak"}' "$moved_home" 'coord.store.password'
store_fail bad-port '{"host":"203.0.113.5","port":70000}' "$moved_home" 'coord.store.port'
store_fail bad-user '{"users":{"worker-dev-02":"two words"}}' "$moved_home" 'coord.store.users'
store_fail bad-database '{"database":""}' "$moved_home" 'coord.store.database'
echo "PASS: coord.store overrides the store host, port, database, user and credentials file, with no fallback"

# The hooks run the pinned coord, so a pin below the v2 floor, or none, fails the render instead of shipping.
pin_render() { # pin_render <name> <pin file content, or - for none>
    local src="$WORK/pin-$1"
    mkdir -p "$src/dot_config/coord" "$src/dot_config/mise/conf.d"
    cp -R "$HERE/.chezmoitemplates" "$src/"
    cp "$HERE/$cfg" "$src/$cfg"
    [[ "$2" == - ]] || printf '%s' "$2" >"$src/dot_config/mise/conf.d/coord.toml"
    render on "$cfg" false "$src" </dev/null >/dev/null 2>"$WORK/pin-$1.err"
}
pin_render ok "$(cat "$HERE/dot_config/mise/conf.d/coord.toml")" || fail "the shipped pin fails the render: $(cat "$WORK/pin-ok.err")"
pin_floor="$(sed -n 's/.*[$]floor := "\([^"]*\)".*/\1/p' "$HERE/.chezmoitemplates/coord-pin")"
[[ "$pin_floor" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "could not parse \$floor from .chezmoitemplates/coord-pin: '$pin_floor'"
IFS=. read -r floor_maj floor_min floor_pat <<<"$pin_floor"
if (( floor_pat > 0 )); then
    below_floor="${floor_maj}.${floor_min}.$((floor_pat - 1))"
elif (( floor_min > 0 )); then
    below_floor="${floor_maj}.$((floor_min - 1)).0"
elif (( floor_maj > 0 )); then
    below_floor="$((floor_maj - 1)).0.0"
else
    fail "cannot compute version below floor $pin_floor"
fi
for bad in '"0.3.8"' "\"$below_floor\"" "\"${pin_floor}-rc.1\"" '"latest"' '""'; do
    if pin_render bad "$(printf '[tools]\n"github:jkp/coord" = %s\n' "$bad")"; then fail "the pin $bad rendered"; fi
    grep -q 'conf.d/coord.toml' "$WORK/pin-bad.err" || fail "the failure for the pin $bad must name the pin file: $(cat "$WORK/pin-bad.err")"
done
if pin_render none -; then fail "a missing pin file rendered"; fi
echo "PASS: only a v2 release pin renders"

# A pin bump reloads the job supervisor, so the reconciler runs the new coord rather than the old one.
loader=run_onchange_after_load-pitchfork.sh.tmpl
bump_src="$WORK/pin-bump"
mkdir -p "$bump_src/dot_config/pitchfork-jobs" "$bump_src/private_Library/private_LaunchAgents"
for f in .chezmoidata.yaml .chezmoitemplates dot_config/mise dot_config/pitchfork-jobs/config.toml.tmpl \
    private_Library/private_LaunchAgents/co.kirkconsulting.pitchfork.plist.tmpl "$loader"; do
    cp -R "$HERE/$f" "$bump_src/$f"
done
render on "$loader" false "$bump_src" tkol </dev/null >"$WORK/loader-before" || fail "$loader doesn't render on tkol"
grep -q '^# jobs' "$WORK/loader-before" || fail "$loader renders no jobs line on tkol: $(cat "$WORK/loader-before")"
printf '[tools]\n"github:jkp/coord" = "%s"\n' "${PIN%.*}.$((${PIN##*.} + 1))" >"$bump_src/dot_config/mise/conf.d/coord.toml"
render on "$loader" false "$bump_src" tkol </dev/null >"$WORK/loader-after" || fail "$loader doesn't render after a pin bump"
! cmp -s "$WORK/loader-before" "$WORK/loader-after" || fail "a coord pin bump leaves $loader unchanged, so pitchfork never reloads"
echo "PASS: a coord pin bump reloads the job supervisor"

# Before an apply writes coord's config, an upgraded host installs the pinned coord (and declared store hosts
# migrate the store when config.toml exists); a fresh host skips both.
installer=run_onchange_before_20-install-coord.sh.tmpl
[[ -z "$(render off "$installer" </dev/null)" ]] || fail "$installer renders on a host without coord"
mise_stub() { # mise_stub <path> <log>: a mise that logs "<MISE_DATA_DIR> <args>". Its install puts a coord that prints
    # "<its path> <args>" in mise's data directory, found as mise finds it. Environment knobs:
    #   FAIL_INSTALL=1      the install fails, as without a GitHub token
    #   MISE_STUB_DATA=dir  the install lands in dir instead of the data directory
    #   FAIL_STORE_INIT=1   coord store init fails
    mkdir -p "$(dirname "$1")"
    {
        printf '#!/bin/sh\nlog=%q\n' "$2"
        cat <<'SH'
printf '%s %s\n' "${MISE_DATA_DIR:-unset}" "$*" >>"$log"
case "$1" in
install)
    [ "${FAIL_INSTALL:-}" != 1 ] || { echo "mise: no GitHub token" >&2; exit 1; }
    d="${MISE_STUB_DATA:-${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}}/installs/github-jkp-coord/${3#*@}"
    mkdir -p "$d" && printf '#!/bin/sh\necho "$0 $*"\n' >"$d/coord" && chmod +x "$d/coord" ;;
x)
    printf 'store migrated\n'
    [ "${FAIL_STORE_INIT:-}" != 1 ] ;;
esac
SH
    } >"$1"
    chmod +x "$1"
}
inst_home="$WORK/installer-home"
inst_data="$inst_home/.local/share/mise"
mise_stub "$inst_home/.local/bin/mise" "$WORK/installer.log"
installer_for() { # installer_for <on|nostore>: the installer as an apply renders it now for $inst_home
    render "$1" "$installer" false "$HERE" testhost "$inst_home" </dev/null >"$WORK/installer-$1.sh" ||
        fail "$installer doesn't render for a $1 coord host"
}
# Fresh coord host (no coord config and no github-jkp-coord install dir): no script, so no mise and no store init.
installer_for on
[[ ! -s "$WORK/installer-on.sh" ]] || fail "$installer renders a script on a fresh host: $(cat "$WORK/installer-on.sh")"
# Upgraded store host without ~/.config/coord/config.toml: installs the pin and skips coord store init.
mkdir -p "$inst_home/.local/share/mise/installs/github-jkp-coord"
installer_for on
HOME="$inst_home" bash "$WORK/installer-on.sh" || fail "$installer failed on an upgraded store host without config"
[[ "$(cat "$WORK/installer.log")" == "$inst_data install -q github:jkp/coord@$PIN" ]] ||
    fail "$installer didn't install only the pinned coord without config: $(cat "$WORK/installer.log")"
# Upgraded store host with ~/.config/coord/config.toml: installs the pin then runs coord store init in order.
mkdir -p "$inst_home/.config/coord"
: >"$inst_home/.config/coord/config.toml"
installer_for on
: >"$WORK/installer.log"
out="$(HOME="$inst_home" bash "$WORK/installer-on.sh" 2>"$WORK/installer.err")" ||
    fail "$installer failed on an upgraded store host with config"
[[ -z "$out" ]] || fail "$installer leaked coord store init stdout: $out"
[[ "$(cat "$WORK/installer.log")" == "$inst_data install -q github:jkp/coord@$PIN"$'\n'"$inst_data x github:jkp/coord@$PIN -- coord store init" ]] ||
    fail "$installer didn't install and migrate in order on an upgraded store host: $(cat "$WORK/installer.log")"
if HOME="$inst_home" FAIL_STORE_INIT=1 bash "$WORK/installer-on.sh" 2>/dev/null; then
    fail "$installer didn't abort when coord store init failed"
fi
# Upgraded non-store host (coord.hosts.<host> = false): installs the pin and skips coord store init even with config.toml.
installer_for nostore
: >"$WORK/installer.log"
HOME="$inst_home" bash "$WORK/installer-nostore.sh" || fail "$installer failed on an upgraded non-store host"
[[ "$(cat "$WORK/installer.log")" == "$inst_data install -q github:jkp/coord@$PIN" ]] ||
    fail "$installer ran coord store init on a non-store host: $(cat "$WORK/installer.log")"
echo "PASS: an apply installs the pinned coord and migrates store hosts before writing coord's config"

# --- coord.miseDataDir: a host whose mise keeps its data elsewhere runs and installs coord there, never the default ---
# A decoy coord at the default path proves each consumer picks the configured install. Absolute, then under the home.
alt_home="$WORK/alt-home"
decoy="$alt_home/.local/share/mise/installs/github-jkp-coord/$PIN/coord"
mkdir -p "$(dirname "$decoy")"
printf '#!/bin/sh\nprintf "decoy:%%s\\n" "$*" >>"%s"\ncat >/dev/null\n' "$WORK/stub.log" >"$decoy"
chmod +x "$decoy"
for setting in "$WORK/alt-data" alt/mise; do
    data="$setting"
    [[ "$setting" == /* ]] || data="$alt_home/$setting"
    export COORD_MISE_DATA="\"$setting\""
    for h in "c- $claude claude-settings.json" "x- $codex codex-config.toml" "a- $antigravity antigravity-hooks.json"; do
        read -r p tpl fixture <<<"$h"
        render on "$tpl" false "$HERE" testhost "$alt_home" <"$FIX/$fixture" >"$WORK/alt-${p}on" ||
            fail "$tpl doesn't render with coord.miseDataDir $setting"
    done
    hook_commands alt- >"$WORK/alt-commands"
    [[ "$(cut -f1,2 "$WORK/alt-commands")" == "$(cut -f1,2 "$WORK/commands")" ]] || fail "coord.miseDataDir $setting changed which hooks render"
    alt_coord="$data/installs/github-jkp-coord/$PIN/coord"
    rm -rf "$data" && mkdir -p "$(dirname "$alt_coord")" && cp "$pinned" "$alt_coord"
    while IFS=$'\t' read -r harness event command; do
        run "$alt_home" "$command" "$merge"
        [[ $rc -eq 0 && "$(cat "$WORK/stub.log")" == "pinned:hook $event"$'\n'"$merge" ]] ||
            fail "$harness $event with coord.miseDataDir $setting ran '$(cat "$WORK/stub.log")', not $alt_coord"
    done <"$WORK/alt-commands"
    render on dot_local/share/coord/shims/executable_gh.tmpl false "$HERE" testhost "$alt_home" </dev/null >"$WORK/gh-shim"
    gh_shim "$alt_home" pr merge 7
    [[ $rc -eq 0 && "$(head -1 "$WORK/stub.log")" == "pinned:gh -- pr merge 7" ]] ||
        fail "the gh shim with coord.miseDataDir $setting ran '$(cat "$WORK/stub.log")', not $alt_coord"
    # Without the configured install the default one never stands in: hooks deny launches, the gh shim denies merges.
    rm "$alt_coord"
    while IFS=$'\t' read -r harness event command; do
        run "$alt_home" "$command" "$merge"
        [[ ! -s "$WORK/stub.log" ]] || fail "$harness $event with coord.miseDataDir $setting fell back to '$(cat "$WORK/stub.log")'"
        [[ "$event" != PreToolUse || "$harness" == antigravity || $rc -eq 2 ]] ||
            fail "$harness without the coord.miseDataDir $setting install didn't block a merge: rc=$rc"
    done <"$WORK/alt-commands"
    gh_shim "$alt_home" pr merge 7
    [[ $rc -ne 0 && ! -s "$WORK/stub.log" ]] || fail "the gh shim with coord.miseDataDir $setting fell back to '$(cat "$WORK/stub.log")'"
done
# A path the hooks, units and job config can't all carry unquoted fails the render rather than ship a broken path.
# shellcheck disable=SC2016,SC2088 # literal settings, never expanded
for bad in 'with space' 'a/../b' '../m' 'm/' 'a//b' './m' '$(id)' '`id`' 'a"b' "a'b" 'a\b' '%h/m' 'a;b' '~/m'; do
    COORD_MISE_DATA="$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$bad")"
    for tpl in dot_local/share/coord/shims/executable_gh.tmpl "$installer" "$claude"; do
        if render on "$tpl" <"$FIX/claude-settings.json" >/dev/null 2>"$WORK/bad.err"; then fail "coord.miseDataDir '$bad' rendered $tpl"; fi
        grep -q 'miseDataDir' "$WORK/bad.err" || fail "coord.miseDataDir '$bad' failed without naming it: $(cat "$WORK/bad.err")"
    done
done
unset COORD_MISE_DATA
echo "PASS: coord.miseDataDir moves the hooks and the gh shim to that install, with no fallback to the default"

# --- Moving coord.miseDataDir, through real applies of the installer, the gh shim and Claude's hooks -----------------
# A host an apply set up installs into the new, empty directory before the gh shim and hooks move to it, or fails the
# apply and leaves them on the old one. Wherever the apply's own MISE_DATA_DIR or XDG_DATA_HOME point, coord lands where
# they look. A fresh host without a GitHub token still applies.
apply_src="$WORK/apply-src"
mkdir -p "$apply_src/dot_config/mise/conf.d" "$apply_src/dot_local/share/coord/shims" "$apply_src/dot_claude"
cp -R "$HERE/.chezmoidata.yaml" "$HERE/.chezmoitemplates" "$HERE/$installer" "$apply_src/"
cp "$HERE/dot_config/mise/conf.d/coord.toml" "$apply_src/dot_config/mise/conf.d/"
cp "$HERE/dot_local/share/coord/shims/executable_gh.tmpl" "$apply_src/dot_local/share/coord/shims/"
cp "$HERE/$claude" "$apply_src/dot_claude/"
capply() { # capply <home> <miseDataDir or ""> [VAR=value...]: chezmoi apply as non-store coord host testhost; output in $WORK/apply.out
    local home="$1" data="$2" over
    shift 2
    over="{\"chezmoi\":{\"hostname\":\"testhost\",\"homeDir\":\"$home\"},\"coord\":{\"hosts\":{\"testhost\":false}"
    [[ -z "$data" ]] || over="$over,\"miseDataDir\":{\"testhost\":\"$data\"}"
    env -u MISE_DATA_DIR -u XDG_DATA_HOME HOME="$home" "$@" "$chezmoi_bin" --source "$apply_src" --config "$WORK/none.toml" \
        --persistent-state "$home/.state.boltdb" --destination "$home" --no-tty --force --override-data "$over}}" apply \
        </dev/null >"$WORK/apply.out" 2>&1
}
ran() { # ran <home>: the coord the applied gh shim and Claude PreToolUse hook run, one line each
    HOME="$1" PATH="$WORK/real-gh:$PATH" "$1/.local/share/coord/shims/gh" pr merge 7 </dev/null 2>&1 | head -1
    printf '%s' "$merge" | env -u COORD_HOOKS_OFF HOME="$1" sh -c "$(python3 -c '
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
print(next(h["command"] for g in hooks for h in g["hooks"] if "coord hook " in h["command"]))' "$1/.claude/settings.json")" 2>&1 | head -1
}
expect_ran() { # expect_ran <home> <data dir> <case>
    local c="$2/installs/github-jkp-coord/$PIN/coord"
    [[ "$(ran "$1")" == "$c gh -- pr merge 7"$'\n'"$c hook PreToolUse" ]] || fail "$3: the gh shim and hooks run '$(ran "$1")', not $c"
}
home="$WORK/apply-home"
mise_stub "$home/.local/bin/mise" "$WORK/apply.log"
mkdir -p "$home/.config/coord" && : >"$home/.config/coord/config.toml" # set up by an earlier apply
capply "$home" "" MISE_DATA_DIR="$WORK/elsewhere" XDG_DATA_HOME="$WORK/elsewhere" || fail "the default apply failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$home/.local/share/mise" "the default directory under an inherited MISE_DATA_DIR"
capply "$home" "$WORK/root-a" || fail "moving to an empty absolute directory failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$WORK/root-a" "moving from the default to an empty absolute directory"
capply "$home" rel/root-b MISE_DATA_DIR="$WORK/elsewhere" || fail "moving to an empty relative directory failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$home/rel/root-b" "moving from one configured directory to another"
[[ ! -e "$WORK/elsewhere" ]] || fail "an inherited MISE_DATA_DIR or XDG_DATA_HOME took coord's install"
if capply "$home" "$WORK/root-c" FAIL_INSTALL=1; then fail "an apply whose install failed succeeded"; fi
expect_ran "$home" "$home/rel/root-b" "after a failed install"
if capply "$home" "$WORK/root-c" MISE_STUB_DATA="$WORK/elsewhere"; then fail "an apply whose install landed elsewhere succeeded"; fi
grep -q "not at $WORK/root-c/" "$WORK/apply.out" || fail "a misplaced install failed without naming where coord must be: $(cat "$WORK/apply.out")"
expect_ran "$home" "$home/rel/root-b" "after an install that landed elsewhere"
capply "$home" "$WORK/root-c" || fail "moving after the failures failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$WORK/root-c" "moving once the install works"
# Back to directories it used before, whose installs are gone: the installer renders as it did then.
rm -rf "$home/.local/share/mise/installs"
capply "$home" "" || fail "moving back to the default directory failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$home/.local/share/mise" "moving back to the default directory after its install was removed"
rm -rf "$WORK/root-a"
capply "$home" "$WORK/root-a" || fail "moving back to $WORK/root-a failed: $(cat "$WORK/apply.out")"
expect_ran "$home" "$WORK/root-a" "moving back to a configured directory after its install was removed"
fresh="$WORK/fresh-home"
mise_stub "$fresh/.local/bin/mise" "$WORK/fresh.log"
capply "$fresh" "$WORK/fresh-root" FAIL_INSTALL=1 || fail "a fresh host without a token failed to apply: $(cat "$WORK/apply.out")"
[[ ! -e "$WORK/fresh.log" ]] || fail "a fresh host ran mise: $(cat "$WORK/fresh.log")"
# Bootstrap then writes coord's config and runs mise install, which puts coord in mise's own default directory. The
# next apply installs it where the hooks look.
mkdir -p "$fresh/.config/coord" && : >"$fresh/.config/coord/config.toml"
env -u MISE_DATA_DIR -u XDG_DATA_HOME HOME="$fresh" "$fresh/.local/bin/mise" install -q "github:jkp/coord@$PIN"
capply "$fresh" "$WORK/fresh-root" || fail "the apply after bootstrap failed: $(cat "$WORK/apply.out")"
expect_ran "$fresh" "$WORK/fresh-root" "the apply after a bootstrap that installed coord elsewhere"
echo "PASS: moving coord.miseDataDir installs there before the hooks move, or fails the apply; fresh hosts still apply"

# A valid config makes coord try the unroutable TEST-NET fixture address and exit 69 (store unreachable).
# Invalid config keys or syntax exit 78 (configuration error) before connecting.
if [[ -n "${COORD_BIN:-}" ]]; then
    coord_bin="$(command -v "$COORD_BIN")" || fail "COORD_BIN not found: $COORD_BIN"
    for pair in "$store_home config-store.toml" "$port_home config-port.toml" "$moved_home config-moved.toml" \
        "$moved_home config-moved-abs.toml"; do
        read -r home_dir cfg_name <<<"$pair"
        rc=0
        HOME="$home_dir" COORD_CONFIG="$WORK/$cfg_name" "$coord_bin" store init 2>"$WORK/e2e.err" || rc=$?
        [[ $rc -eq 69 ]] || fail "coord did not load $cfg_name (exit $rc): $(cat "$WORK/e2e.err")"
    done
    echo "PASS: $("$coord_bin" --version) loads the rendered configs (default, custom port and coord.store)"

    empty_path="$WORK/empty-path"
    mkdir -p "$empty_path"
    dummy_head="0123456789abcdef0123456789abcdef01234567"
    for pair in "$store_home config-store.toml" "$nostore_home config-nostore.toml"; do
        read -r home_dir cfg_name <<<"$pair"
        rc=0
        out="$(HOME="$home_dir" PATH="$empty_path" COORD_CONFIG="$WORK/$cfg_name" \
            "$coord_bin" check-merge --json --repo supertest-ai/supertest --pr 1 --head "$dummy_head" 2>"$WORK/e2e.err")" || rc=$?
        [[ $rc -eq 0 ]] || fail "coord check-merge did not allow supertest-ai/supertest with $cfg_name (exit $rc): $out $(cat "$WORK/e2e.err")"
        python3 -c 'import json, sys; d = json.loads(sys.argv[1]); assert d["allow"] is True and d["reason"] == "repo_owned", d' "$out" \
            || fail "coord check-merge did not allow supertest-ai/supertest as repo_owned with $cfg_name: $out"

        rc=0
        out="$(HOME="$home_dir" PATH="$empty_path" COORD_CONFIG="$WORK/$cfg_name" \
            "$coord_bin" check-merge --json --repo jkp/dotfiles --pr 1 --head "$dummy_head" 2>"$WORK/e2e.err")" || rc=$?
        [[ $rc -ne 0 ]] || fail "coord check-merge unexpectedly allowed jkp/dotfiles without a verdict/store with $cfg_name: $out"
        python3 -c 'import json, sys; d = json.loads(sys.argv[1]); assert d["allow"] is False and d["reason"] != "repo_owned", d' "$out" \
            || fail "coord check-merge did not deny jkp/dotfiles as coord-gated with $cfg_name: $out"
    done
    echo "PASS: $("$coord_bin" --version) allows supertest-ai/supertest as repo_owned without a store while gating jkp/*"
fi
