#!/bin/bash
# mise run fleet-deploy (real mise, this repo's mise.toml): it applies main here, fails when this
# host didn't apply the commit, then waits until every host with a store reports the commit or a
# descendant applied in `coord status --fleet`. It fails at once on a host's failure from this deploy
# or for the commit. It names a host already failing before the deploy in every wait line, and fails on
# it 10 minutes (two timer cycles) in unless it moves past that failure. It fails when a host still lags at the deadline,
# telling failing hosts from ones that just haven't reported. It skips the wait under a coord
# too old to record applied commits (a pin rolled back below 0.4.11). dotfiles-apply, chezmoi, mise,
# coord, sleep and date +%s (30 seconds later per sleep) are stubs; git is real.
#
#   ./tests/fleet-deploy.sh
# shellcheck disable=SC2015,SC2016 # stubs are single-quoted scripts; fail exits
set -euo pipefail
# Under a git hook GIT_DIR and GIT_INDEX_FILE point at this repository: git here must not touch it.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; echo "--- output"; cat "$WORK/out"; echo "--- log"; cat "$WORK/log"; exit 1; }

MISE="$(command -v mise)" || { echo "FAIL: mise isn't installed"; exit 1; }
command -v jq >/dev/null || { echo "FAIL: jq isn't installed"; exit 1; }
BIN="$WORK/home/.local/bin"
mkdir -p "$BIN"
ln -s "$("$MISE" which jq 2>/dev/null || command -v jq)" "$BIN/jq" # a real jq: under the fake HOME the mise shim for jq runs the stub mise
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
# dotfiles-apply records $APPLIED (default: the commit) unless APPLY_BROKEN.
stub dotfiles-apply 'echo "dotfiles-apply $*" >> "$LOG"; [ -z "${APPLY_BROKEN:-}" ] || exit 1
    mkdir -p "$HOME/.local/state/dotfiles-apply"; echo "${APPLIED:-$SHA}" > "$HOME/.local/state/dotfiles-apply/applied"'
# Hosts a and b (or $HOSTS) have a store, c doesn't.
stub chezmoi 'case "$*" in *"not \$s"*) echo "c " ;; *) echo "${HOSTS:-a b} " ;; esac'
stub mise 'case "$1" in x) shift 2; exec "$@" ;; esac'
# The 40th sleep kills the task, so one that never stops waiting fails instead of spinning.
stub sleep 'echo "sleep $*" >> "$LOG"; [ "$(grep -c ^sleep "$LOG")" -lt 40 ] || kill "$PPID"'
stub date '[ "$*" = +%s ] || exec /bin/date "$@"; echo $((T0 + 30 * $(grep -c ^sleep "$LOG")))'
# coord lists --applied in its help when APPLIED_FLAG is set. Host a has applied $SHA; b reports $OLD for the first
# $LAG_POLLS polls, then ${B_APPLIED:-$SHA}, or nothing under B_SILENT. $FAILURES holds the fleet's failure rows.
stub coord 'case "$*" in
    "fleet report --help") [[ -z "${APPLIED_FLAG:-}" ]] || echo "--applied <NAME=SHA>" ;;
    "status --fleet --json") n=$(grep -c "^poll" "$LOG"); echo poll >> "$LOG"
        [ -z "${STORE_DOWN:-}" ] || exit 69
        b="${B_APPLIED:-$SHA}"; [ "$n" -ge "${LAG_POLLS:-0}" ] || b="$OLD"
        applied="{\"host\":\"a\",\"name\":\"dotfiles\",\"sha\":\"$SHA\"},{\"host\":\"b\",\"name\":\"other\",\"sha\":\"$SHA\"}"
        [ -n "${B_SILENT:-}" ] || applied="$applied,{\"host\":\"b\",\"name\":\"dotfiles\",\"sha\":\"$b\"}"
        echo "{\"schema\":\"coord.status/1\",\"fleet\":{\"drift\":[],\"applied\":[$applied],\"failures\":[${FAILURES:-}]}}"
        [ "$b" = "$SHA" ] && [ -z "${B_SILENT:-}${FAILURES:-}" ] || exit 1 ;;
    "status --fleet") echo "coord status --fleet" >> "$LOG"; exit 1 ;;
esac'

src="$WORK/home/.local/share/chezmoi"
git init -q "$src"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
OLD="$(git -C "$src" rev-parse HEAD)"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
SHA="$(git -C "$src" rev-parse HEAD)"
git -C "$src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m three
NEW="$(git -C "$src" rev-parse HEAD)"
# failure <host> <key> <since>: a failure row.
failure() { echo "{\"host\":\"$1\",\"name\":\"dotfiles\",\"key\":\"$2\",\"since\":\"$3\"}"; }
past=2000-01-01T00:00:00.000000Z future=2999-01-01T00:00:00.000000Z

# deploy [env...]: the task for $SHA. Exit status in $status.
deploy() {
    status=0
    : > "$WORK/log"
    (cd "$HERE" && env "$@" T0="$(date +%s)" HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" LOG="$WORK/log" SHA="$SHA" OLD="$OLD" \
        MISE_TRUSTED_CONFIG_PATHS="$HERE" MISE_TASK_RUN_AUTO_INSTALL=false MISE_YES=1 \
        "$MISE" run -q fleet-deploy "$SHA" --timeout "${TIMEOUT:-20}" </dev/null >"$WORK/out" 2>&1) || status=$?
}

# b's stale failure from an older commit, and a's from a later one, don't stop the wait.
deploy APPLIED_FLAG=1 LAG_POLLS=2 B_APPLIED="$NEW" FAILURES="$(failure b "${OLD:0:12}-0bad" "$past"),$(failure a "${NEW:0:12}-0bad" "$future")"
[[ $status -eq 0 && "$(grep -c '^poll' "$WORK/log")" -eq 3 ]] &&
    grep -qx "coord status --fleet" "$WORK/log" && grep -q "b.*$OLD" "$WORK/out" && ! grep -qF "$SHA" "$WORK/out" ||
    fail "didn't apply here, then wait, naming the lagging host, until every host applied the commit or a descendant"
grep -qw c "$WORK/out" || fail "a host without a store wasn't named as unchecked"

TIMEOUT=0 deploy APPLIED_FLAG=1 B_SILENT=1
[[ $status -ne 0 ]] && grep -q '^ *b\b' "$WORK/out" && ! grep -q '^ *a\b' "$WORK/out" || fail "a host that never reported counted as applied"

for row in "$(failure b fetch-0bad "$future")" "$(failure b "${SHA:0:12}-0bad" "$past")"; do
    deploy APPLIED_FLAG=1 LAG_POLLS=99 FAILURES="$row"
    [[ $status -ne 0 && "$(grep -c '^poll' "$WORK/log")" -eq 1 ]] && grep -q "b.*$(jq -r .key <<<"$row")" "$WORK/out" ||
        fail "a host's failure from this deploy or for the commit didn't fail at once, naming host and key: $row"
done

# b was already failing on an older commit and never moves past it: it is named with its key and time in the
# first wait line, waited on for a while, then failed on before the deadline, naming it.
deploy APPLIED_FLAG=1 LAG_POLLS=99 FAILURES="$(failure b "${OLD:0:12}-0bad" "$past")"
grep -m1 waiting -A2 "$WORK/out" | grep -q "b: .*FAILING dotfiles=${OLD:0:12}-0bad since $past" ||
    fail "a host already failing before the deploy wasn't named, with its key and time, in the first wait line"
[[ $status -ne 0 && "$(grep -c '^poll' "$WORK/log")" -gt 1 ]] && grep -q "haven't applied" "$WORK/out" && ! grep -q "after 20 minutes" "$WORK/out" &&
    grep -A1 "failing since before" "$WORK/out" | grep -q "b: .*${OLD:0:12}-0bad" ||
    fail "a host still failing two timer cycles into the deploy wasn't waited on, then failed on by name"

# At the deadline, a failing host and one that just hasn't reported are told apart.
TIMEOUT=0 deploy APPLIED_FLAG=1 HOSTS="a b d" LAG_POLLS=99 FAILURES="$(failure b "${OLD:0:12}-0bad" "$past")"
[[ $status -ne 0 ]] && grep -A1 "failing since before" "$WORK/out" | grep -q "b: .*${OLD:0:12}-0bad since $past" &&
    grep -A1 "not reported yet" "$WORK/out" | grep -q "d: nothing reported" ||
    fail "the deadline's report didn't tell a failing host from one that hasn't reported"

deploy APPLIED_FLAG=1 STORE_DOWN=1
[[ $status -ne 0 && "$(grep -c '^poll' "$WORK/log")" -eq 1 ]] || fail "an unreachable store was waited out"

deploy APPLIED_FLAG=1 APPLIED="$OLD"
[[ $status -ne 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a host that didn't apply the commit wasn't a failure"

deploy APPLIED_FLAG=1 APPLY_BROKEN=1
[[ $status -ne 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a failed apply here wasn't a failure"

TIMEOUT=0 deploy APPLIED_FLAG=1 LAG_POLLS=99
[[ $status -ne 0 ]] && grep -q "b.*$OLD" "$WORK/out" || fail "a host that still lags at the deadline wasn't a failure"

deploy LAG_POLLS=99
[[ $status -eq 0 ]] && ! grep -q "^poll" "$WORK/log" || fail "a coord that records no applied commits wasn't skipped"
echo "PASS: fleet-deploy applies here, waits for every host to apply the commit, and fails on a host that didn't apply, failed or still lags"
