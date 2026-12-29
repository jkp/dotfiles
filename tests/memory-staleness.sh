#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Constraint: under a git hook GIT_DIR and GIT_INDEX_FILE point at this repository, which git here must not touch.
unset $(git rev-parse --local-env-vars)
PYTHONDONTWRITEBYTECODE=1 mise x uv@latest -- uvx --with pytest pytest -q -p no:cacheprovider \
    "$HERE/dot_agents/skills/memory-staleness/tests"
