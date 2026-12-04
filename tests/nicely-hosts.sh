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
        managed --include files </dev/null
}
conf=.config/mise/conf.d/nicely.toml
nconf=.config/nicely/config.toml

hosts="$(sed -n '/^nicely:/,/^[^ ]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p' "$HERE/.chezmoidata.yaml")"
[ -n "$hosts" ] || fail "no nicely.hosts in .chezmoidata.yaml"
for h in $hosts; do
    for os in darwin linux; do
        managed "$os" "$h" | grep -qx "$conf" || fail "$os $h doesn't get $conf"
        managed "$os" "$h" | grep -qx "$nconf" || fail "$os $h doesn't get $nconf"
    done
done
for machine in "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if managed $machine | grep -qx "$conf"; then fail "$machine gets $conf"; fi
    # shellcheck disable=SC2086
    if managed $machine | grep -qx "$nconf"; then fail "$machine gets $nconf"; fi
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
grep -qF '"github:supertest-ai/nicely" = "0.5.1"' "$src" || fail "$conf doesn't pin nicely 0.5.1"

echo "PASS: nicely's pin, environment and config file reach only nicely.hosts"
