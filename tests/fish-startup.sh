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

# T3 Code snapshots PATH with `$SHELL -ilc` and no TTY on stdin: interactive by flag, but nobody
# is at a prompt, so it must get shims too.
probe_path="$(env -u __MISE_DIFF -u __MISE_SESSION -u __MISE_ORIG_PATH PATH="$MISE_DIR:$FISH_DIR:/usr/bin:/bin" \
    fish --no-config -i -c "source '$HERE/dot_config/fish/config.fish'; string join : \$PATH" </dev/null)"
grep -q 'mise/shims' <<<"$probe_path" || fail "interactive-without-TTY config.fish didn't add mise/shims to PATH: $probe_path"
grep -q 'mise/installs/' <<<"$probe_path" && fail "interactive-without-TTY config.fish froze versioned mise/installs/ on PATH: $probe_path"
echo "PASS: interactive fish without a TTY (T3 Code's PATH probe) uses mise --shims"

# A real terminal keeps live activation (installs on PATH, refreshed each prompt).
probe='source '"'$HERE/dot_config/fish/config.fish'"'; string join : $PATH'
if [[ "$(uname)" == Darwin ]]; then tty_cmd=(script -q /dev/null fish --no-config -i -c "$probe")
else tty_cmd=(script -qec "fish --no-config -i -c $(printf %q "$probe")" /dev/null); fi
tty_path="$(env -u __MISE_DIFF -u __MISE_SESSION -u __MISE_ORIG_PATH PATH="$MISE_DIR:$FISH_DIR:/usr/bin:/bin" \
    "${tty_cmd[@]}" </dev/null | tr -d '\r')"
grep -q 'mise/installs/' <<<"$tty_path" || fail "interactive fish on a TTY lost live mise activation: $tty_path"
echo "PASS: interactive fish on a TTY uses live mise activation"

# T3 Code's no-TTY interactive probe must also get zero output from chezmoi-drift.fish,
# even when $XDG_CACHE_HOME/chezmoi-check already contains a cached drift banner.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/cache"
echo 'dotfiles drift detected' > "$WORK/cache/chezmoi-check"
drift_out="$(env -u CI XDG_CACHE_HOME="$WORK/cache" \
    fish --no-config -i -c "source '$HERE/dot_config/fish/conf.d/chezmoi-drift.fish'" </dev/null 2>&1)"
[[ -z "$drift_out" ]] || fail "no-TTY interactive probe printed chezmoi-drift banner: $drift_out"
echo "PASS: interactive fish without a TTY produces zero output from chezmoi-drift.fish"
