#!/bin/bash
# Removes undeclared mise npm installs of claude-code and codex (jkp/coord#98). Their shims shadowed
# the native binaries in ~/.local/bin, and mise refuses to run a shim inside an untrusted directory.
# Removes each one only where its native binary exists, so a host that relies on the mise copy keeps it.
set -euo pipefail
mise="$HOME/.local/bin/mise"
[ -x "$mise" ] || exit 0
for pair in claude:npm:@anthropic-ai/claude-code codex:npm:@openai/codex; do
  bin=${pair%%:*} tool=${pair#*:}
  [ -x "$HOME/.local/bin/$bin" ] || continue
  "$mise" ls --installed "$tool" 2>/dev/null | grep -q . || continue
  "$mise" uninstall --all "$tool"
done
"$mise" reshim
