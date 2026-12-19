#!/bin/bash
# Verify that dot_config/mise/config.toml trusts T3 Code worktrees under
# ~/.t3/worktrees and project checkouts under ~/Development, so mise shims never
# exit 1 when T3 spawns a provider session in either.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/home/.config/mise" "$TMP/home/.t3/worktrees/nicely/feat-branch"
cp "$HERE/dot_config/mise/config.toml" "$TMP/home/.config/mise/config.toml"
printf '[env]\nMISE_TRUST_TEST_OK = "1"\n' > "$TMP/home/.t3/worktrees/nicely/feat-branch/mise.toml"

# Run mise with a clean env (no CI/GITHUB_ACTIONS/MISE_* leakage) and detached
# from any controlling TTY so untrusted configs fail cleanly instead of prompting.
run_mise() {
  local dir="$1"
  shift
  (
    cd "$dir"
    env -i \
      PATH="$PATH" \
      HOME="$TMP/home" \
      XDG_CONFIG_HOME="$TMP/home/.config" \
      XDG_DATA_HOME="$TMP/data" \
      XDG_STATE_HOME="$TMP/state" \
      XDG_CACHE_HOME="$TMP/cache" \
      MISE_GLOBAL_CONFIG_FILE="$TMP/home/.config/mise/config.toml" \
      MISE_AUTO_INSTALL=0 \
      MISE_OFFLINE=1 \
      python3 -c 'import subprocess, sys; sys.exit(subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, start_new_session=True).returncode)' \
      mise "$@"
  )
}

out="$(run_mise "$TMP/home/.t3/worktrees/nicely/feat-branch" env -s bash)"
grep -q 'MISE_TRUST_TEST_OK=1' <<<"$out" || {
  echo "FAIL: mise did not trust nested worktree mise.toml under ~/.t3/worktrees" >&2
  echo "$out" >&2
  exit 1
}

# A T3 project's main checkout (where non-worktree threads run) must load too.
mkdir -p "$TMP/home/Development/network-config"
printf '[env]\nMISE_TRUST_TEST_OK = "1"\n' > "$TMP/home/Development/network-config/mise.toml"
out="$(run_mise "$TMP/home/Development/network-config" env -s bash)"
grep -q 'MISE_TRUST_TEST_OK=1' <<<"$out" || {
  echo "FAIL: mise did not trust a project checkout under ~/Development" >&2
  echo "$out" >&2
  exit 1
}

# Verify a path outside the trusted roots is still NOT trusted by default.
mkdir -p "$TMP/home/untrusted-repo"
printf '[env]\nSHOULD_NOT_LOAD = "1"\n' > "$TMP/home/untrusted-repo/mise.toml"
# Expect a trust refusal specifically: newer mise errors out of `trust --show`
# too, so only `env` failing with "not trusted" proves the config stayed untrusted.
if untrusted_out="$(run_mise "$TMP/home/untrusted-repo" env -s bash 2>&1)"; then
  echo "FAIL: mise unexpectedly loaded an untrusted mise.toml outside the trusted roots" >&2
  exit 1
fi
grep -q 'not trusted' <<<"$untrusted_out" || {
  echo "FAIL: expected mise to refuse untrusted-repo as untrusted, got: $untrusted_out" >&2
  exit 1
}

echo "PASS: mise trusts ~/.t3/worktrees and ~/Development (and keeps other paths untrusted)"
