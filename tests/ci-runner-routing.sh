#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$HERE/.github/workflows/test.yml"

# A mise shim can be on PATH even when actionlint is inactive.
if command -v actionlint >/dev/null && actionlint -version >/dev/null 2>&1; then
  actionlint "$WORKFLOW"
fi

python3 - "$WORKFLOW" <<'PY'
import json
import re
import sys
from pathlib import Path

workflow = Path(sys.argv[1]).read_text()


def runner_for(selector, event):
    if not selector.startswith('${{'):
        return selector

    # Support the workflow's property lookup and `guard && value || value` form.
    expression = re.fullmatch(
        r"\$\{\{\s*([\w.]+)\s*&&\s*'([^']+)'\s*\|\|\s*fromJSON\('([^']+)'\)\s*\}\}",
        selector,
    )
    assert expression, f'Unsupported runs-on expression: {selector}'
    property_path, hosted, labels = expression.groups()
    value = {'github': {'event': event}}
    for key in property_path.split('.'):
        value = value.get(key) if isinstance(value, dict) else None
    return hosted if value else json.loads(labels)


events = {
    'push to main': {'ref': 'refs/heads/main'},
    'same-repo PR': {'pull_request': {'head': {'repo': {'fork': False}}}},
    'fork PR': {'pull_request': {'head': {'repo': {'fork': True}}}},
}
jobs = {
    'scope': ('ubuntu-latest', ['self-hosted', 'linux', 'x64', 'jkp-ephemeral']),
    'test': ('ubuntu-latest', ['self-hosted', 'linux', 'x64', 'jkp-ephemeral']),
    'test-macos': ('macos-latest', ['self-hosted', 'macOS', 'ARM64', 'jkp-personal']),
}
failures = []
for job, (hosted, labels) in jobs.items():
    job_block = re.search(rf'(?ms)^  {re.escape(job)}:\n(.*?)(?=^  \S|^\S|\Z)', workflow)
    assert job_block, f'Missing job: {job}'
    selector = re.search(r'^    runs-on: (.+)$', job_block[1], re.MULTILINE)
    assert selector, f'Missing runs-on for {job}'
    for name, event in events.items():
        expected = hosted if name == 'fork PR' else labels
        actual = runner_for(selector[1].strip(), event)
        if actual != expected:
            failures.append(f'{job} on {name}: expected {expected!r}, got {actual!r}')

if failures:
    sys.exit('\n'.join(failures))
print('PASS: scope, test and test-macos route push, same-repo PR, and fork PR events')
PY
