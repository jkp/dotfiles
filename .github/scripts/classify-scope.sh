#!/bin/bash
# Decide whether the macOS job can skip. Reads changed paths on stdin, one per
# line; $1 is the event name. Prints mac=false only for a pull request that
# touches nothing but agent skills and the root README.md/CLAUDE.md: those are
# read by tests that also run on Linux, and chezmoi ignores both root files.
# Anything else (pushes, an empty diff, any other path, quoted odd names) prints
# mac=true, so doubt always runs everything.
set -euo pipefail

event="${1:?usage: classify-scope.sh <event-name> < changed-paths}"
changed="$(cat)"

if [[ "$event" == pull_request && -n "$changed" ]] \
    && ! grep -qvE '^(dot_agents/skills/.|README\.md$|CLAUDE\.md$)' <<<"$changed"; then
    echo mac=false
else
    echo mac=true
fi
