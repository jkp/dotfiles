#!/bin/bash
# nicely (the CPU and memory governor) is opt-in by hostname in .chezmoidata.yaml
# (nicely.hosts): a listed host gets its mise pin, config/environment, and canonical
# agent guidance in ~/.agents/AGENTS.md; control hosts preserve prior behavior.
#
#   ./tests/nicely-hosts.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
cz() { # cz <os> <hostname> <chezmoi args...>
    local os="$1" host="$2"
    shift 2
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}}" \
        "$@" </dev/null
}
managed() { cz "$1" "$2" managed --include files; }
managed_all() { cz "$1" "$2" managed --include files,symlinks; }
render_agents() { cz "$1" "$2" cat "$WORK/home/.agents/AGENTS.md"; }

conf=.config/mise/conf.d/nicely.toml
nconf=.config/nicely/config.toml
agents=.agents/AGENTS.md
tmpl="$HERE/dot_agents/AGENTS.md.tmpl"
frag="$HERE/.chezmoitemplates/nicely-agent-guidance.md"

[[ -f "$tmpl" ]] || fail "missing $tmpl"
[[ ! -e "$HERE/dot_agents/AGENTS.md" ]] || fail "plain dot_agents/AGENTS.md must be replaced by AGENTS.md.tmpl"
[[ -f "$frag" ]] || fail "missing $frag"

# Provenance stays in the template fragment, and neither template shells out at render time.
for token in 'supertest-ai/nicely' 'docs/agent-guidance.md' '6e001f2247ea7a1a3b0ab51bb0dadae2834b5005'; do
    grep -qF "$token" "$frag" || fail "$frag lacks provenance token: $token"
done
for f in "$tmpl" "$frag"; do
    if grep -qE '\{\{[^}]*\b(output|outputList)\b' "$f"; then
        fail "$f contains a runtime shellout in template"
    fi
done

hosts="$(sed -n '/^nicely:/,/^[^ ]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p' "$HERE/.chezmoidata.yaml")"
[ -n "$hosts" ] || fail "no nicely.hosts in .chezmoidata.yaml"
for h in $hosts; do
    for os in darwin linux; do
        managed "$os" "$h" | grep -qx "$conf" || fail "$os $h doesn't get $conf"
        managed "$os" "$h" | grep -qx "$nconf" || fail "$os $h doesn't get $nconf"
        managed "$os" "$h" | grep -qx "$agents" || fail "$os $h doesn't get $agents"
        if managed_all "$os" "$h" | grep -qE '^\.claude/rules/.*nicely'; then
            fail "$os $h ships a duplicate Claude rule for nicely"
        fi
    done
done
for machine in "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if managed $machine | grep -qx "$conf"; then fail "$machine gets $conf"; fi
    # shellcheck disable=SC2086
    if managed $machine | grep -qx "$nconf"; then fail "$machine gets $nconf"; fi
    # shellcheck disable=SC2086
    managed $machine | grep -qx "$agents" || fail "$machine doesn't get $agents"
    # shellcheck disable=SC2086
    if managed_all $machine | grep -qE '^\.claude/rules/.*nicely'; then
        fail "$machine ships a duplicate Claude rule for nicely"
    fi
done

src="$HERE/dot_config/mise/conf.d/nicely.toml"
[ -f "$src" ] || fail "no $src"
for line in 'NICELY = "1"' 'SUPERTEST_MOON_GATE = "0"' 'NICELY_SERVE_ARGS = "--sched group --feedback --idle-exit 0"' '"github:supertest-ai/nicely" = "'; do
    grep -qF "$line" "$src" || fail "$conf lacks: $line"
done
if grep -qi 'nicely' "$HERE/dot_config/mise/config.toml"; then fail "nicely is set for every machine in config.toml"; fi

# Agent shells don't load mise's [env]; nicely >= 0.5.1 reads this file instead. It must match
# the mise env, which wrappers pinned below 0.5.1 still use.
ncsrc="$HERE/dot_config/nicely/config.toml"
[ -f "$ncsrc" ] || fail "no $ncsrc"
grep -qx 'govern = true' "$ncsrc" || fail "$nconf doesn't turn governing on"
serve="$(sed -n 's/^NICELY_SERVE_ARGS = //p' "$src")"
grep -qx "serve = $serve" "$ncsrc" || fail "$nconf serve differs from NICELY_SERVE_ARGS ($serve)"
grep -qF '"github:supertest-ai/nicely" = "0.7.0"' "$src" || fail "$conf doesn't pin nicely 0.7.0"

# Render canonical fragment and rendered AGENTS.md for opted-in hosts vs control hosts.
cz darwin tkol execute-template '{{ template "nicely-agent-guidance.md" . }}' >"$WORK/frag.md"
for h in $hosts; do
    for os in darwin linux; do
        render_agents "$os" "$h" >"$WORK/on-${os}-${h}.md"
    done
done
render_agents linux some-box >"$WORK/off-linux-some-box.md"
render_agents darwin agatas-mac >"$WORK/off-darwin-agatas-mac.md"

python3 - "$WORK" "$hosts" <<'PY'
import pathlib, sys

work = pathlib.Path(sys.argv[1])
hosts = sys.argv[2].split()
frag = (work / "frag.md").read_text()

assert frag.startswith("## Be nice on shared machines\n"), "fragment must start with canonical heading"
assert "Source:" not in frag and "6e001f2247ea7a1a3b0ab51bb0dadae2834b5005" not in frag, "provenance comment leaked into rendered fragment"
assert "Do not set `NICELY=0`, unset `NICELY`, or run" in frag, "fragment missing unreachable-server rule"
assert "nicely --cpus 1..8 --mem-per-worker 500M --key myproject:rust-tests" in frag, "fragment missing canonical example"

on_files = [work / f"on-{os}-{h}.md" for h in hosts for os in ("darwin", "linux")]
off_files = [work / "off-linux-some-box.md", work / "off-darwin-agatas-mac.md"]

on_ref = on_files[0].read_text()
for p in on_files:
    text = p.read_text()
    assert text == on_ref, f"{p.name} differs from {on_files[0].name}"
    assert frag in text, f"{p.name} missing verbatim canonical guidance"
    assert "configuring-tasks" in text, f"{p.name} lost configuring-tasks pointer"
    assert "When `command -v nicely` finds it" not in text, f"{p.name} kept old nicely blurb"
    assert "NICELY=1" not in text, f"{p.name} must not key on NICELY=1"
    assert "Source:" not in text, f"{p.name} leaked template provenance comment"

off_ref = off_files[0].read_text()
for p in off_files:
    text = p.read_text()
    assert text == off_ref, f"{p.name} differs from {off_files[0].name}"
    assert "## Be nice on shared machines" not in text, f"{p.name} leaked canonical nicely guidance"
    assert "Do not set `NICELY=0`" not in text, f"{p.name} leaked nicely fallback rule"
    assert "When `command -v nicely` finds it" in text, f"{p.name} lost prior nicely blurb"
    assert "configuring-tasks" in text, f"{p.name} lost configuring-tasks pointer"
    assert "NICELY=1" not in text, f"{p.name} must not key on NICELY=1"

# Unrelated instructions before and after the nicely block are identical across opted-in and control hosts.
before_anchor = "  - Any command where you need to see initial output but don't need it to run forever\n"
after_anchor = "\n## When Scripts Are Slow, Go Native\n"
assert on_ref.split(before_anchor)[0] == off_ref.split(before_anchor)[0], "instructions before nicely block diverged"
assert on_ref.split(after_anchor)[1] == off_ref.split(after_anchor)[1], "instructions after nicely block diverged"
PY

# End-to-end apply into throwaway homes: symlinks resolve cleanly for both Claude and Codex.
for case in "darwin tkol on" "darwin agatas-mac off"; do
    read -r os host mode <<<"$case"
    dest="$WORK/apply-$host"
    mkdir -p "$dest"
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state-$host.boltdb" \
        --destination "$dest" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}}" \
        apply --exclude=scripts,externals,encrypted </dev/null
    [[ -L "$dest/.claude/CLAUDE.md" && -L "$dest/.codex/AGENTS.md" ]] || fail "$host missing agent symlinks"
    [[ ! -e "$dest/.claude/rules/nicely-agent-guidance.md" ]] || fail "$host created duplicate Claude rule"
    for link in "$dest/.claude/CLAUDE.md" "$dest/.codex/AGENTS.md"; do
        if [[ "$mode" == on ]]; then
            grep -qF '## Be nice on shared machines' "$link" || fail "$host $link lacks canonical guidance"
            grep -qF 'configuring-tasks' "$link" || fail "$host $link lacks configuring-tasks pointer"
            # shellcheck disable=SC2016 # literal markdown backticks
            if grep -qF 'When `command -v nicely` finds it' "$link"; then fail "$host $link kept old nicely blurb"; fi
        else
            if grep -qF '## Be nice on shared machines' "$link"; then fail "$host $link got canonical guidance"; fi
            # shellcheck disable=SC2016 # literal markdown backticks
            grep -qF 'When `command -v nicely` finds it' "$link" || fail "$host $link lost prior nicely blurb"
        fi
    done
    if [[ "$mode" == on ]]; then
        [[ -f "$dest/$conf" && -f "$dest/$nconf" ]] || fail "$host missing nicely config files"
    else
        [[ ! -e "$dest/$conf" && ! -e "$dest/$nconf" ]] || fail "$host received nicely config files"
    fi
done

echo "PASS: nicely's pin, environment, config file, and agent guidance reach only nicely.hosts"
