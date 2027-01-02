#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HERE/dot_local/bin/executable_docker-prune"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

mkdir "$WORK/bin"
cat > "$WORK/bin/docker" <<STUB
#!/bin/sh
echo "docker \$*" >> "$WORK/calls"
! grep -qx "\$1" "$WORK/docker.fails" 2>/dev/null
STUB
chmod +x "$WORK/bin/docker"
run() { : > "$WORK/calls"; PATH="$WORK/bin:/usr/bin:/bin" "$BIN" > "$WORK/out" 2>&1; }

run || fail "a normal run failed: $(cat "$WORK/out")"
want='docker info
docker system df
docker image prune -f --filter until=168h
docker builder prune -a -f --filter until=168h
docker system df'
[ "$(cat "$WORK/calls")" = "$want" ] || fail "expected info, df, 7-day image and cache prunes, df; got: $(cat "$WORK/calls")"
grep -q 'Before:' "$WORK/out" && grep -q 'After:' "$WORK/out" || fail "disk use not labelled before and after: $(cat "$WORK/out")"
echo "PASS: prunes only cache and untagged images idle for 7 days, logging disk use around it"

echo info > "$WORK/docker.fails"
run || fail "stopped Docker should exit 0: $(cat "$WORK/out")"
[ "$(cat "$WORK/calls")" = "docker info" ] || fail "pruned while Docker was stopped: $(cat "$WORK/calls")"
grep -q 'not running' "$WORK/out" || fail "no skip reason: $(cat "$WORK/out")"
echo "PASS: does nothing while Docker is stopped"

echo image > "$WORK/docker.fails"
run && fail "a failed prune exited 0"
grep -q 'docker builder prune' "$WORK/calls" || fail "a failed image prune skipped the cache prune: $(cat "$WORK/calls")"
echo "PASS: a failed step fails the run, after the rest still ran"

echo "OK: docker-prune"
