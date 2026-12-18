#!/bin/bash
# Removes the undeclared mise npm installs of claude-code and codex. Their shims shadowed the native
# binaries in ~/.local/bin, and `mise run review` refuses to run a reviewer through a mise shim.
# Removes each one only where its native binary exists, so a host that relies on the mise copy keeps it.
# No pre-check: `mise uninstall --all` of a tool that isn't installed warns and exits 0, and any real
# mise error fails the apply instead of being skipped.
set -euo pipefail
mise="$HOME/.local/bin/mise"
[ -x "$mise" ] || { echo "remove-stale-agent-shims: no mise at $mise" >&2; exit 1; }
for pair in claude:npm:@anthropic-ai/claude-code codex:npm:@openai/codex; do
  bin=${pair%%:*} tool=${pair#*:}
  [ -x "$HOME/.local/bin/$bin" ] || { echo "remove-stale-agent-shims: keeping $tool, no native $bin"; continue; }
  "$mise" uninstall --all "$tool"
done
"$mise" reshim
