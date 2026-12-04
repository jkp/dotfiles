#!/bin/bash
# A fish shell starts silently: the pinned zoxide's init (from config.fish)
# must not warn on fish 4, which embeds its functions instead of shipping them.
#
#   ./tests/fish-startup.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*"; exit 1; }
command -v fish >/dev/null && command -v mise >/dev/null || { echo "SKIP: needs fish and mise"; exit 0; }

ZOXIDE="$(sed -n 's/^zoxide = "\(.*\)"/\1/p' "$HERE/dot_config/mise/config.toml")"
[[ -n "$ZOXIDE" ]] || fail "no zoxide pin in dot_config/mise/config.toml"
grep -qF 'zoxide init fish --cmd n | source' "$HERE/dot_config/fish/config.fish" ||
    fail "config.fish no longer runs zoxide's init the way this test does"

# Keep first-install progress outside the shell output being checked.
mise install "zoxide@$ZOXIDE"

out="$(mise exec "zoxide@$ZOXIDE" -- fish --no-config -c 'zoxide init fish --cmd n | source; functions -q n; or echo "no n function"' 2>&1)"
[[ -z "$out" ]] || fail "zoxide $ZOXIDE's fish init isn't silent on fish $(fish --version | awk '{print $NF}'): $out"
echo "PASS: zoxide $ZOXIDE initialises silently on fish $(fish --version | awk '{print $NF}')"

# Non-interactive fish (e.g. T3 Code's login-shell PATH snapshot) activates mise with --shims so
# tool upgrades take effect immediately instead of freezing on versioned install directories.
MISE_DIR="$(dirname "$(command -v mise)")"
FISH_DIR="$(dirname "$(command -v fish)")"
shim_path="$(env -u __MISE_DIFF -u __MISE_SESSION -u __MISE_ORIG_PATH PATH="$MISE_DIR:$FISH_DIR:/usr/bin:/bin" \
    fish --no-config -c "source '$HERE/dot_config/fish/config.fish'; string join : \$PATH")"
grep -q 'mise/shims' <<<"$shim_path" || fail "non-interactive config.fish didn't add mise/shims to PATH: $shim_path"
grep -q 'mise/installs/' <<<"$shim_path" && fail "non-interactive config.fish froze versioned mise/installs/ on PATH: $shim_path"
echo "PASS: non-interactive fish uses mise --shims"
