#!/bin/bash
# The memory-staleness skill ships a scanner with its own pytest suite.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Under a git hook GIT_DIR/GIT_INDEX_FILE point at this repo; the tests' own
# `git init/add` in a temp dir would then rewrite this repo's index and config.
unset $(compgen -e | grep '^GIT_') || true
PYTHONDONTWRITEBYTECODE=1 mise x uv@latest -- uvx --with pytest pytest -q -p no:cacheprovider \
    "$HERE/dot_agents/skills/memory-staleness/tests"
