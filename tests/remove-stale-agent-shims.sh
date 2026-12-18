#!/bin/bash
# shellcheck disable=SC2016 # the stubs' bodies expand when the stubs run
# run_after_remove-stale-agent-shims removes a mise shim for claude or codex by uninstalling every mise
# install that provides it, including one that isn't active (a global npm package inside a mise node).
# Stub mise and npm stand in for the real ones in a throwaway HOME.
#
#   ./tests/remove-stale-agent-shims.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

home="$WORK/home" mise_dir="$WORK/home/.local/share/mise"
export LOG="$WORK/log"
exe() { mkdir -p "$(dirname "$1")" && printf '#!/bin/bash\n%s\n' "$2" >"$1" && chmod +x "$1"; }
run() { HOME="$home" PATH=/usr/bin:/bin bash "$HERE/run_after_remove-stale-agent-shims.sh" >"$WORK/out" 2>&1; }

setup() {
  rm -rf "$home" "$LOG" && mkdir -p "$mise_dir/shims"
  exe "$home/.local/bin/claude" ''
  exe "$home/.local/bin/codex" ''
  # Like mise: a shim for every bin of every install, active or not; uninstall removes the tool's installs.
  # The paths are fixed when it's written, so it can't touch the real HOME's mise.
  exe "$home/.local/bin/mise" "d='$mise_dir'; m='$home/.local/bin/mise'"'; echo "mise $*" >>"$LOG"
case "$1" in
  reshim) rm -f "$d"/shims/*; for b in "$d"/installs/*/*/bin/*; do [ -e "$b" ] && ln -sf "$m" "$d/shims/${b##*/}"; done; true ;;
  uninstall) s="${3#npm:}"; s="${s#@}"; rm -rf "$d/installs/npm-${s//\//-}" ;;
esac'
}
# node_global <version> <pkg> <bin>: <pkg> installed with npm install -g into that mise node.
node_global() {
  local n="$mise_dir/installs/node/$1"
  exe "$n/bin/node" ''
  exe "$n/bin/npm" 'echo "npm $* node=$(command -v node)" >>"$LOG"; [ "$1 $2" = "uninstall -g" ] && rm -rf "${0%/*}/../lib/node_modules/$3" && for l in "${0%/*}"/*; do [ -e "$l" ] || rm "$l"; done'
  exe "$n/lib/node_modules/$2/cli.js" ''
  ln -s "../lib/node_modules/$2/cli.js" "$n/bin/$3"
}

# tkol: claude only from an inactive node's global npm (plus mise's version symlink), codex from mise's npm backend.
setup
node_global 22.14.0 @anthropic-ai/claude-code claude
ln -s 22.14.0 "$mise_dir/installs/node/22"
exe "$mise_dir/installs/npm-openai-codex/0.1.0/bin/codex" ''
"$home/.local/bin/mise" reshim
run || fail "exit $?: $(cat "$WORK/out")"
[ ! -e "$mise_dir/shims/claude" ] && [ ! -e "$mise_dir/shims/codex" ] || fail "shims left: $(ls "$mise_dir/shims")"
[ ! -e "$mise_dir/installs/node/22.14.0/lib/node_modules/@anthropic-ai/claude-code" ] || fail "claude still in node 22.14.0"
[ -e "$mise_dir/installs/node/22.14.0/bin/node" ] || fail "removed node itself"
[ ! -e "$mise_dir/installs/npm-openai-codex" ] || fail "codex still installed by mise"
grep -q "^npm uninstall -g @anthropic-ai/claude-code node=$mise_dir/installs/node/22[^ ]*/bin/node$" "$LOG" ||
  fail "npm didn't run with its own node first on PATH: $(cat "$LOG")"

# A provider it can't attribute stays and fails the apply.
setup
exe "$mise_dir/installs/python/3.12.0/bin/claude" ''
"$home/.local/bin/mise" reshim
! run || fail "succeeded with an unknown provider: $(cat "$WORK/out")"
grep -q "remove it by hand" "$WORK/out" || fail "no remove-by-hand message: $(cat "$WORK/out")"
[ -e "$mise_dir/installs/python/3.12.0/bin/claude" ] || fail "removed an unknown provider"

echo "PASS: remove-stale-agent-shims"
