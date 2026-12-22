#!/bin/bash
# dotfiles-apply: does nothing when main hasn't moved, retries a fetch it can't make quietly,
# and alerts and starts a repair thread once per (commit, error), at most one thread per 6 hours.
# Real git and perl; chezmoi, mise, coord and t3 are stubs.
#
#   ./tests/dotfiles-apply.sh
# shellcheck disable=SC2015,SC2016 # stubs are single-quoted scripts; fail exits
set -euo pipefail
# Under a git hook GIT_DIR and GIT_INDEX_FILE point at this repository: git here must not touch it.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; echo "--- output"; cat "$WORK/out"; echo "--- log"; cat "$WORK/log" 2>/dev/null; exit 1; }

export HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" GIT_CONFIG_GLOBAL=/dev/null
state="$XDG_STATE_HOME/dotfiles-apply"
BIN="$HOME/.local/bin"
mkdir -p "$BIN"
stub() { printf '#!/bin/bash\n%s\n' "$2" >"${3:-$BIN}/$1"; chmod +x "${3:-$BIN}/$1"; }
# chezmoi is only reachable through `mise x chezmoi@<pin>`, as on a host where it isn't pinned globally.
TOOLS="$WORK/tools"
mkdir -p "$TOOLS"
# chezmoi fails while $WORK/broken exists, with a number that differs every run. While $WORK/restart exists it
# leaves a supervisor restart, as the pitchfork loader does, that logs what had been applied and recorded by then,
# and fails while $WORK/restart-broken exists.
stub chezmoi "[ ! -e $WORK/restart ] || echo '[ ! -e $WORK/restart-broken ] || { echo launchctl bootstrap failed; exit 5; }; echo \"restart applied \$(cat $state/applied) reported \$(cat $state/reported)\" >>$WORK/restart.log' >\"\$DOTFILES_APPLY_RESTART_PITCHFORK\"; while [ \"\$1\" != --source ]; do shift; done; echo \"chezmoi applied \$(git -C \"\$2\" rev-parse HEAD)\" >>$WORK/log; [ ! -e $WORK/broken ] || { echo \"error \$RANDOM\$RANDOM: \$(cat $WORK/broken)\"; exit 1; }" "$TOOLS"
stub mise "[ \"\$1\" = x ] || exit 0; shift; [ \"\$1\" = -- ] || { echo \"mise x \$1\" >>$WORK/log; PATH=$TOOLS:\$PATH; shift; }; shift; exec \"\$@\""
# coord lists --applied in its help unless $WORK/old-coord exists, can't run at all while $WORK/coord-down
# does, and fails like an unreachable store while $WORK/store-down does.
stub coord "case \"\$*\" in --version) [ ! -e $WORK/coord-down ] ;; *--help) [ -e $WORK/old-coord ] || echo '--applied <NAME=SHA>' ;; *) echo \"coord \$*\" >>$WORK/log; [ ! -e $WORK/store-down ] || exit 69 ;; esac"
stub t3 "cat >>$WORK/t3.msg; echo \"t3 \$*\" >>$WORK/log; [ ! -e $WORK/t3-down ] && echo thread-\$RANDOM"

git init -q -b main "$WORK/origin"
commit() { git -C "$WORK/origin" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
mkdir -p "$WORK/origin/dot_config/mise"
cp "$HERE/dot_config/mise/config.toml" "$WORK/origin/dot_config/mise/"
git -C "$WORK/origin" add .
commit one
git clone -q "$WORK/origin" "$HOME/.local/share/chezmoi"
run() { status=0; : >"$WORK/log"; "$HERE/dot_local/bin/executable_dotfiles-apply" "$@" >"$WORK/out" 2>&1 || status=$?; }
tip() { git -C "$WORK/origin" rev-parse HEAD; }

run
[[ $status -eq 0 && "$(cat "$state/applied")" == "$(tip)" ]] && grep -qx "chezmoi applied $(tip)" "$WORK/log" &&
    grep -qx "coord fleet report --applied dotfiles=$(tip)" "$WORK/log" || fail "main wasn't applied and recorded"
grep -qx "mise x chezmoi@$(sed -nE 's/^chezmoi = "([^"]+)".*/\1/p' "$HERE/dot_config/mise/config.toml")" "$WORK/log" ||
    fail "chezmoi didn't run at the pin in dot_config/mise/config.toml"
run
[[ $status -eq 0 && ! -s "$WORK/log" ]] || fail "an unchanged main was applied again"
echo "PASS: applies main once, then does nothing until it moves"

commit two
echo "a file changed since chezmoi wrote it" >"$WORK/broken"
run
[[ $status -eq 1 ]] && grep -q "^t3 thread start" "$WORK/log" && grep -q "a file changed since" "$WORK/t3.msg" &&
    grep -q "$(tip)" "$WORK/t3.msg" || fail "a new failure didn't alert and start a repair thread with its error and commit"
grep -qx "coord fleet report --failed dotfiles=$(sed -n 's/^key //p' "$state/failed")" "$WORK/log" || fail "the failure wasn't recorded in coord with its key"
run
[[ $status -eq 0 ]] && grep -q "^chezmoi applied" "$WORK/log" && ! grep -q "^t3" "$WORK/log" ||
    fail "the same failure alerted or started a thread again, or wasn't retried"
[[ "$(cat "$state/applied")" != "$(tip)" ]] || fail "a failed commit was recorded as applied"
echo "PASS: one alert and one repair thread per failure, which is retried quietly"

commit three
touch "$WORK/store-down"
run
[[ $status -eq 1 ]] && ! grep -q "^t3" "$WORK/log" || fail "a second failure within 6 hours didn't alert, or started a thread"
grep -q "^coord fleet report --failed" "$WORK/log" || fail "a failure wasn't reported to coord while its store was down"
rm "$WORK/store-down"
echo 0 >"$state/last-repair"
touch "$WORK/t3-down"
run
[[ $status -eq 0 && "$(tail -n 1 "$WORK/out")" == *"couldn't start a repair thread"* ]] || fail "T3 being down wasn't reported"
rm "$WORK/t3-down"
run
grep -q "^t3 thread start" "$WORK/log" || fail "the repair thread wasn't started once T3 was back"
echo "PASS: at most one repair thread per host per 6 hours, retried while T3 is down"

rm "$WORK/broken"
mv "$WORK/origin" "$WORK/gone"
run
[[ $status -eq 0 && ! -s "$WORK/log" ]] || fail "an unreachable origin wasn't a quiet retry"
echo $(($(date +%s) - 7200)) >"$state/fetch-failing-since"
run
[[ $status -eq 1 ]] && grep -qF "$WORK/origin" "$state/failed.log" && grep -q "^coord fleet report --failed dotfiles=fetch-" "$WORK/log" ||
    fail "an origin unreachable for hours didn't alert with git's error and record it in coord"
run
[[ $status -eq 0 ]] || fail "an origin that stays unreachable alerted again"
mv "$WORK/gone" "$WORK/origin"
run
[[ $status -eq 0 && "$(cat "$state/applied")" == "$(tip)" && ! -e "$state/failed" ]] || fail "the fixed commit wasn't applied, or the failure kept"
echo "PASS: an unreachable origin is retried quietly for an hour, then alerts once, and a fix clears the failure"

# The supervisor restart an apply asks for stops the job doing the run, so it runs on its own, after the run
# has applied the commit. coord gets the applied commit only from the first run after the restart succeeds.
# One that fails alerts on the next run and is retried, and once it succeeds the failure is cleared, in coord too.
restarted() { for _ in $(seq 50); do [ -e "$state/restart-pitchfork" ] && [ ! -e "$state/restart-pitchfork.failed" ] || break; sleep 0.1; done; }
unreported() { ! grep -q "^coord fleet report --applied" "$WORK/log" || fail "$1 reported the commit applied before the supervisor restart succeeded"; }
commit restart
touch "$WORK/restart"
prior="$(cat "$state/reported")"
run
unreported "the run that left a restart"
rm "$WORK/restart"
restarted
[[ $status -eq 0 && "$(cat "$WORK/restart.log" 2>/dev/null)" == "restart applied $(tip) reported $prior" && ! -e "$state/restart-pitchfork" ]] ||
    fail "the supervisor restart didn't run once, after the commit was applied and before it was recorded: $(cat "$WORK/restart.log" "$state/restart-pitchfork.log" 2>&1)"
run
[[ $status -eq 0 ]] && grep -qx "coord fleet report --applied dotfiles=$(tip)" "$WORK/log" || fail "the run after a restart succeeded didn't record the commit"
commit restart-broken
touch "$WORK/restart" "$WORK/restart-broken"
run
unreported "the run that left a failing restart"
rm "$WORK/restart"
restarted
run
[[ $status -eq 1 ]] && grep -q "bootstrap failed" "$state/failed.log" && grep -q "^coord fleet report --failed dotfiles=pitchfork-" "$WORK/log" ||
    fail "a failed supervisor restart didn't alert and record the failure in coord"
run
unreported "a run retrying a failed restart"
restarted
run
[[ $status -eq 0 ]] && ! grep -q "^t3" "$WORK/log" || fail "a supervisor restart that keeps failing alerted again"
rm "$WORK/restart-broken"
restarted
run
unreported "a run retrying a restart that then succeeds"
restarted
run
[[ $status -eq 0 && ! -e "$state/restart-pitchfork" && ! -e "$state/failed" ]] && grep -qx "coord fleet report --applied dotfiles=$(tip)" "$WORK/log" ||
    fail "a supervisor restart that succeeded on retry didn't clear its failure, in coord too"
echo "PASS: a supervisor restart runs once the run is done, the commit is recorded once it succeeds, and one that fails alerts once and is retried"

# A run while another holds the lock leaves it alone; --wait applies once it's free.
commit four
perl -MFcntl=:flock -e 'open(F, ">", $ARGV[0]) or die; flock(F, LOCK_EX); sleep 2' "$state/lock" &
sleep 0.5
run
[[ $status -eq 0 && ! -s "$WORK/log" ]] || fail "a run went ahead while another held the lock"
run --wait
wait
[[ $status -eq 0 && "$(cat "$state/applied")" == "$(tip)" ]] || fail "--wait didn't apply once the lock was free"
echo "PASS: runs never overlap, and --wait waits its turn"

# A fetch that recovers with nothing new to apply still clears the failure coord recorded.
mv "$WORK/origin" "$WORK/gone"
echo $(($(date +%s) - 7200)) >"$state/fetch-failing-since"
run
mv "$WORK/gone" "$WORK/origin"
run
[[ $status -eq 0 ]] && ! grep -q "^chezmoi" "$WORK/log" && grep -qx "coord fleet report --applied dotfiles=$(tip)" "$WORK/log" ||
    fail "a recovered fetch didn't clear coord's failure by re-reporting the applied commit"
echo "PASS: a recovered fetch clears coord's failure without applying again"

# An apply while coord's store is down, or coord can't run, still counts; later runs record it in coord without
# applying again, as they do for a commit an older dotfiles-apply applied without recording it.
for down in store-down coord-down; do
    commit "$down"
    touch "$WORK/$down"
    run
    [[ $status -eq 0 && "$(cat "$state/applied")" == "$(tip)" && "$(cat "$state/reported")" != "$(tip)" ]] ||
        fail "$down: an apply coord couldn't record wasn't kept as applied and unreported"
    rm "$WORK/$down"
    run
    [[ $status -eq 0 ]] && ! grep -q "^chezmoi" "$WORK/log" && grep -qx "coord fleet report --applied dotfiles=$(tip)" "$WORK/log" ||
        fail "$down: an applied commit coord hadn't recorded wasn't reported on the next run"
    run
    [[ $status -eq 0 && ! -s "$WORK/log" ]] || fail "$down: a commit coord recorded was reported again"
done
echo "PASS: an applied commit is reported to coord until it lands"

# A coord without --applied (a pin rolled back below 0.4.11) gets the plain report, and no failure report.
commit five
touch "$WORK/old-coord"
run
[[ $status -eq 0 ]] && grep -qx "coord fleet report" "$WORK/log" || fail "an older coord didn't get the plain report"
echo broken >"$WORK/broken"
commit six
run
! grep -q "^coord" "$WORK/log" || fail "an older coord was sent a failure report"
echo "PASS: an older coord gets the plain report it understands"
