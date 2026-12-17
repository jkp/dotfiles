#!/bin/bash
# A supervised nicely server moves to a new pin at its next idle moment, never by a restart
# that would drop busy tasks' grants. Stubs stand in for mise and systemctl.
#
#   ./tests/nicely-retire.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
SCRIPT="$HERE/run_onchange_after_restart-supervised-nicely.sh.tmpl"

host="$(sed -n '/^nicely:/,/^[^ ]/{/^  supervised:/,/^  [a-z]/s/^ *- *\([A-Za-z0-9.-]*\).*/\1/p;}' "$HERE/.chezmoidata.yaml" | head -1)"
[ -n "$host" ] || fail "no nicely.supervised host in .chezmoidata.yaml"
chezmoi --source "$HERE" --config "$WORK/none.toml" execute-template \
    --override-data "{\"chezmoi\":{\"os\":\"linux\",\"hostname\":\"$host\"}}" <"$SCRIPT" >"$WORK/hook.sh"

mkdir "$WORK/bin" "$WORK/apply-run"
run_dir="$WORK/run"  # the user manager's runtime dir, where the unit's server listens
sock="$run_dir/nicely-$(id -u)/nicely.sock"
# `mise x ... -- nicely retire` records which socket dir it would use and exits $RETIRE_RC.
cat >"$WORK/bin/mise" <<STUB
#!/bin/bash
[[ \$1 == x ]] || exit 0
echo "\${XDG_RUNTIME_DIR:-} \${NICELY_SOCK:-}" >"$WORK/client-env"
exit "\$RETIRE_RC"
STUB
cat >"$WORK/bin/systemctl" <<STUB
#!/bin/bash
case "\$*" in
    "--user show-environment") echo "XDG_RUNTIME_DIR=$run_dir" ;;
    "--user is-active --quiet nicely.service") ;;
    *) echo "systemctl \$*" >>"$WORK/restarts" ;;
esac
STUB
chmod +x "$WORK/bin/"*
mkdir -p "$(dirname "$sock")"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sock"

run() { # run <retire exit code>; sets rc and out
    rm -f "$WORK/restarts" "$WORK/client-env"
    rc=0
    # An apply over non-interactive ssh: its runtime dir isn't the manager's, and NICELY_SOCK points elsewhere.
    out="$(PATH="$WORK/bin:$PATH" RETIRE_RC="$1" XDG_RUNTIME_DIR="$WORK/apply-run" NICELY_SOCK="$WORK/other.sock" \
        bash "$WORK/hook.sh" 2>&1)" || rc=$?
}

for r in 0 76; do
    run "$r"
    [ "$rc" = 0 ] || fail "retire exit $r: hook exits $rc ($out)"
    [ -f "$WORK/client-env" ] || fail "retire exit $r: hook never asks the server to retire"
    [ "$(cat "$WORK/client-env")" = "$run_dir " ] || fail "retire exit $r: client misses the unit's socket ($(cat "$WORK/client-env"))"
    [ ! -e "$WORK/restarts" ] || fail "retire exit $r: hook restarts the server ($(cat "$WORK/restarts"))"
done

run 70
[ "$rc" != 0 ] || fail "a failed retire (exit 70) passes"
[ ! -e "$WORK/restarts" ] || fail "a failed retire restarts the server"

rm "$sock"
run 0
[ "$rc" != 0 ] || fail "a running unit without its socket passes silently"
[ ! -e "$WORK/client-env" ] || fail "a running unit without its socket still asks some server to retire"

echo "PASS: the supervised nicely hook retires the unit's server when idle and never restarts it"
