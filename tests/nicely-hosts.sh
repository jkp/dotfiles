#!/bin/bash
# nicely (the CPU and memory governor) is opt-in by hostname in .chezmoidata.yaml
# (nicely.hosts): a listed host gets its mise pin and environment, no other machine does.
#
#   ./tests/nicely-hosts.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
# Targets chezmoi would manage for <os> <hostname>.
managed() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" \
        managed --include dirs,files,symlinks </dev/null
}
conf=.config/mise/conf.d/nicely.toml
nconf=.config/nicely/config.toml
guide=.config/nicely/agent-guidance.md
agy=.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config
agy_src="$HERE/private_dot_t3/private_userdata/private_providers/private_antigravity/private_ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/config"
agy_rule="$agy/AGENTS.md"
agy_skill="$agy/skills/configuring-tasks"
coord_skills=()
for l in "$agy_src/skills"/symlink_*; do
    [[ -f "$l" ]] || continue
    s="$(basename "$l")"
    s="${s#symlink_}"
    [[ "$s" == configuring-tasks ]] && continue
    coord_skills+=("$s")
done
(( ${#coord_skills[@]} > 0 )) || fail "no Antigravity coord skill symlinks found in $agy_src/skills"
mkdir -p "$WORK/home/$agy"
printf '{}\n' >"$WORK/home/$agy/hooks.json"

hosts="$(sed -n '/^nicely:/,/^[^ ]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p' "$HERE/.chezmoidata.yaml")"
[ -n "$hosts" ] || fail "no nicely.hosts in .chezmoidata.yaml"
for h in $hosts; do
    for os in darwin linux; do
        m="$(managed "$os" "$h")"
        grep -qx "$conf" <<<"$m" || fail "$os $h doesn't get $conf"
        grep -qx "$nconf" <<<"$m" || fail "$os $h doesn't get $nconf"
        grep -qx "$guide" <<<"$m" || fail "$os $h doesn't get $guide"
        grep -Fxq "$agy_rule" <<<"$m" || fail "$os $h doesn't get the Antigravity rule"
        grep -Fxq "$agy_skill" <<<"$m" || fail "$os $h doesn't get the Antigravity skill link"
    done
done
coord_hosts="$(sed -n '/^coord:/,/^[^ ]/{/^  hosts:/,/^  [^ ]/s/^    \([A-Za-z0-9.-]*\):.*/\1/p;}' "$HERE/.chezmoidata.yaml")"
[ -n "$coord_hosts" ] || fail "no coord.hosts in .chezmoidata.yaml"
for h in $coord_hosts; do
    for os in darwin linux; do
        m="$(managed "$os" "$h")"
        grep -Fxq "$agy_rule" <<<"$m" || fail "$os coord host $h doesn't get the Antigravity rule"
        for s in "${coord_skills[@]}"; do
            grep -Fxq "$agy/skills/$s" <<<"$m" || fail "$os coord host $h doesn't get Antigravity skill $s"
        done
    done
done
for machine in "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    m="$(managed $machine)"
    if grep -qx "$conf" <<<"$m"; then fail "$machine gets $conf"; fi
    if grep -qx "$nconf" <<<"$m"; then fail "$machine gets $nconf"; fi
    if grep -qx "$guide" <<<"$m"; then fail "$machine gets $guide"; fi
    if grep -Fxq "$agy_rule" <<<"$m"; then fail "$machine gets the Antigravity rule"; fi
    if grep -Fxq "$agy/skills" <<<"$m"; then fail "$machine gets the Antigravity skills directory"; fi
    if grep -Fxq "$agy_skill" <<<"$m"; then fail "$machine gets the Antigravity skill link"; fi
    for s in "${coord_skills[@]}"; do
        if grep -Fxq "$agy/skills/$s" <<<"$m"; then fail "$machine gets Antigravity coord skill $s"; fi
    done
done

# The third-party installer populates the shared skill. Exercise both targets through apply.
mkdir -p "$WORK/home/.agents/skills/configuring-tasks" "$WORK/home/.config/nicely" "$WORK/home/$agy/skills"
printf '%s\n' 'upstream skill fixture' >"$WORK/home/.agents/skills/configuring-tasks/SKILL.md"
chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
    --destination "$WORK/home" --no-tty --override-data '{"chezmoi":{"hostname":"orchestra"}}' \
    apply "$WORK/home/$guide" "$WORK/home/$agy_rule" "$WORK/home/$agy_skill" </dev/null
python3 - "$WORK/home/$agy_rule" "$HERE/dot_agents/AGENTS.md" "$WORK/home/$guide" <<'PY' \
    || fail "Antigravity rule on nicely+coord host misses shared instructions or installed guidance"
import pathlib, sys
rendered = pathlib.Path(sys.argv[1]).read_text()
agents = pathlib.Path(sys.argv[2]).read_text()
guide = pathlib.Path(sys.argv[3]).read_text()
assert agents.strip() in rendered and guide.strip() in rendered, "unexpected rendered AGENTS.md"
PY
cmp -s "$WORK/home/$agy_skill/SKILL.md" "$WORK/home/.agents/skills/configuring-tasks/SKILL.md" \
    || fail "Antigravity skill misses the shared upstream skill"

# A synthetic coord-only host (not in nicely.hosts) gets AGENTS.md without nicely guidance,
# all coord skills, and no configuring-tasks link.
coord_only_home="$WORK/coord-only-home"
mkdir -p "$coord_only_home/$agy"
printf '{}\n' >"$coord_only_home/$agy/hooks.json"
coord_only_data='{"chezmoi":{"os":"linux","hostname":"coord-only-box"},"coord":{"hosts":{"coord-only-box":false}},"nicely":{"hosts":[]}}'
coord_only_managed="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/coord-only-state.boltdb" \
    --destination "$coord_only_home" --no-tty --override-data "$coord_only_data" \
    managed --include dirs,files,symlinks </dev/null)"
grep -Fxq "$agy_rule" <<<"$coord_only_managed" || fail "coord-only host misses $agy_rule"
for s in "${coord_skills[@]}"; do
    grep -Fxq "$agy/skills/$s" <<<"$coord_only_managed" || fail "coord-only host misses $agy/skills/$s"
done
if grep -Fxq "$agy_skill" <<<"$coord_only_managed"; then
    fail "coord-only host gets $agy_skill"
fi
chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/coord-only-state.boltdb" \
    --destination "$coord_only_home" --no-tty --override-data "$coord_only_data" \
    cat "$coord_only_home/$agy_rule" </dev/null >"$WORK/coord-only-agy.md"
python3 - "$WORK/coord-only-agy.md" "$HERE/dot_agents/AGENTS.md" "$WORK/home/$guide" <<'PY' \
    || fail "Antigravity rule on coord-only host misses shared instructions or includes nicely guidance"
import pathlib, sys
rendered = pathlib.Path(sys.argv[1]).read_text()
agents = pathlib.Path(sys.argv[2]).read_text()
guide = pathlib.Path(sys.argv[3]).read_text()
assert agents.strip() in rendered and guide.strip() not in rendered, "unexpected coord-only AGENTS.md"
PY

# A synthetic nicely-only host (not in coord.hosts) gets AGENTS.md and configuring-tasks,
# and none of the coord skills.
nicely_only_home="$WORK/nicely-only-home"
mkdir -p "$nicely_only_home/$agy"
printf '{}\n' >"$nicely_only_home/$agy/hooks.json"
nicely_only_data='{"chezmoi":{"os":"linux","hostname":"nicely-only-box"},"coord":{"hosts":{}},"nicely":{"hosts":["nicely-only-box"]}}'
nicely_only_managed="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/nicely-only-state.boltdb" \
    --destination "$nicely_only_home" --no-tty --override-data "$nicely_only_data" \
    managed --include dirs,files,symlinks </dev/null)"
grep -Fxq "$agy_rule" <<<"$nicely_only_managed" || fail "nicely-only host misses $agy_rule"
grep -Fxq "$agy_skill" <<<"$nicely_only_managed" || fail "nicely-only host misses $agy_skill"
for s in "${coord_skills[@]}"; do
    if grep -Fxq "$agy/skills/$s" <<<"$nicely_only_managed"; then
        fail "nicely-only host gets $agy/skills/$s"
    fi
done

src="$HERE/dot_config/mise/conf.d/nicely.toml"
[ -f "$src" ] || fail "no $src"
for line in 'NICELY = "1"' 'SUPERTEST_MOON_GATE = "0"' 'NICELY_SERVE_ARGS = "--sched group --feedback --idle-exit 0 --status-http 127.0.0.1:9448"' '"github:supertest-ai/nicely" = "'; do
    grep -qF "$line" "$src" || fail "$conf lacks: $line"
done
if grep -qi 'nicely' "$HERE/dot_config/mise/config.toml"; then fail "nicely is set for every machine in config.toml"; fi

# Agent shells don't load mise's [env]; nicely >= 0.5.1 reads this file instead. It must match
# the mise env, which wrappers pinned below 0.5.1 still use.
ncsrc="$HERE/dot_config/nicely/config.toml.tmpl"
[ -f "$ncsrc" ] || fail "no $ncsrc"
grep -qx 'govern = true' "$ncsrc" || fail "$nconf doesn't turn governing on"
serve="$(sed -n 's/^NICELY_SERVE_ARGS = //p' "$src")"
grep -qx "serve = $serve" "$ncsrc" || fail "$nconf serve differs from NICELY_SERVE_ARGS ($serve)"
grep -qF '"github:supertest-ai/nicely" = "0.11.2"' "$src" || fail "$conf doesn't pin nicely 0.11.2"

# Only a host whose server a supervisor owns tells wrappers so; elsewhere they still start one.
rendered() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}}" \
        cat "$WORK/home/${3:-$nconf}" </dev/null
}
supervised="$(sed -n '/^nicely:/,/^[^ ]/{/^  supervised:/,/^  [a-z]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p;}' "$HERE/.chezmoidata.yaml")"
[ -n "$supervised" ] || fail "no nicely.supervised in .chezmoidata.yaml"
for h in $hosts; do
    flag="$(rendered linux "$h" | python3 -c 'import sys,tomllib;print(tomllib.loads(sys.stdin.read()).get("supervised", False))')"
    # The restart script assumes a per-user nicely.service; a host with a system service stays out.
    restart="$(rendered linux "$h" restart-supervised-nicely.sh)"
    if grep -qx "$h" <<<"$supervised"; then
        [ "$flag" = True ] || fail "$h is supervised but its $nconf doesn't say so"
        [ -n "$restart" ] || fail "$h is supervised but gets no restart script"
    else
        [ "$flag" = False ] || fail "$h isn't supervised but its $nconf says it is"
        [ -z "$restart" ] || fail "$h isn't supervised but gets the restart script"
    fi
done

# Exercise the documented edit-and-re-add workflow using a throwaway source.
# Using a template for this file would make re-add silently skip local edits.
for host in tkol some-box; do
    src_test="$WORK/source-$host"
    home_test="$WORK/dest-$host"
    mkdir -p "$src_test/dot_agents" "$home_test/.agents"
    cp "$HERE"/dot_agents/AGENTS.md* "$src_test/dot_agents/"
    cz_agents() {
        chezmoi --source "$src_test" --config "$WORK/none.toml" --destination "$home_test" \
            --override-data "{\"chezmoi\":{\"hostname\":\"$host\"}}" --no-tty "$@" </dev/null
    }
    instructions="$home_test/.agents/AGENTS.md"
    cz_agents apply "$instructions"
    printf '\nKeep this round-trip instruction.\n' >>"$instructions"
    cz_agents re-add "$instructions"
    [[ -z "$(cz_agents status "$instructions")" ]] || fail "$host cannot re-add shared instructions"
    cmp "$instructions" "$src_test/dot_agents/AGENTS.md" || fail "$host re-add missed the edit"
done

echo "PASS: Nicely's pin, config and guidance are host-scoped, and shared instructions can be re-added"
