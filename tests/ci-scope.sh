#!/bin/bash
# The `scope` job decides once whether a PR touches only skills/docs. Exercise the
# classifier with fixture file lists, then check the real workflow wires it up:
# test-macos skips on such PRs, the Linux job takes over the skill-reading tests,
# and superseded PR runs are cancelled.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLASSIFY="$HERE/.github/scripts/classify-scope.sh"
WORKFLOW="$HERE/.github/workflows/test.yml"
fail() { echo "FAIL: $*" >&2; exit 1; }

# classify <event> <file>... -> prints the mac= output
classify() {
    local event="$1"
    shift
    local IFS=$'\n'
    printf '%s\n' "$@" | bash "$CLASSIFY" "$event"
}
want() { # want <label> <expected> <event> <file>...
    local label="$1" expected="$2" actual
    shift 2
    actual="$(classify "$@")" || fail "$label: classifier failed"
    [[ "$actual" == "mac=$expected" ]] || fail "$label: expected mac=$expected, got $actual"
    echo "PASS: $label"
}

want "skills-only PR skips mac" false pull_request dot_agents/skills/personal-beads/SKILL.md dot_agents/skills/jamie-merge-gate/rules.md
want "skills plus root docs skips mac" false pull_request dot_agents/skills/x/SKILL.md README.md CLAUDE.md
want "mixed PR runs mac" true pull_request dot_agents/skills/x/SKILL.md mise.toml
want "agent instructions are tested, so they run mac" true pull_request dot_agents/AGENTS.md
want "a nested README is deployed, so it runs mac" true pull_request dot_config/kanata/README.md
want "a sibling directory is not a skill" true pull_request dot_agents/skills-extra/x
want "empty diff runs mac" true pull_request
want "push runs mac even for skills-only files" true push dot_agents/skills/x/SKILL.md
want "filenames with spaces are matched whole" false pull_request "dot_agents/skills/a b/SKILL.md"

python3 - "$WORKFLOW" <<'PY'
import re
import sys
from pathlib import Path

workflow = Path(sys.argv[1]).read_text()
failures = []


def job(name):
    block = re.search(rf'(?ms)^  {re.escape(name)}:\n(.*?)(?=^  \S|^\S|\Z)', workflow)
    if not block:
        sys.exit(f'FAIL: missing job {name}')
    return block[1]


def field(block, key):
    found = re.search(rf'^    {key}: (.+)$', block, re.MULTILINE)
    return found[1].strip() if found else None


def truthy(condition, mac):
    # Only the workflow's own condition forms: [!cancelled() &&] needs.scope.outputs.mac ==|!= 'x'
    if condition is None:
        return True
    condition = re.sub(r'^\$\{\{\s*|\s*\}\}$', '', condition.strip())
    condition = re.sub(r'^!cancelled\(\)\s*&&\s*', '', condition)
    match = re.fullmatch(r"needs\.scope\.outputs\.mac\s*(==|!=)\s*'(\w+)'", condition)
    if not match:
        sys.exit(f'FAIL: unsupported condition: {condition}')
    equal = (mac == match[2])
    return equal if match[1] == '==' else not equal


scope, test, macos = job('scope'), job('test'), job('test-macos')

if field(scope, 'runs-on') != 'ubuntu-latest':
    failures.append('scope should run on ubuntu-latest')
if not re.search(r'^    outputs:\n\s+mac: \$\{\{ steps\.\w+\.outputs\.mac \}\}$', scope, re.MULTILINE):
    failures.append('scope must expose a mac output')
for name, block in (('test', test), ('test-macos', macos)):
    if field(block, 'needs') != 'scope':
        failures.append(f'{name} must need scope')
if field(macos, 'if') != "${{ !cancelled() && needs.scope.outputs.mac != 'false' }}":
    failures.append(f"test-macos has the wrong if: {field(macos, 'if')}")
if field(test, 'if') != '${{ !cancelled() }}':
    failures.append('test must run even when scope fails, so the required check never skips')

# Steps of the Linux job: (condition, run text)
steps = [
    (field_if[1] if (field_if := re.search(r'^        if: (.+)$', step, re.MULTILINE)) else None,
     (re.search(r'(?ms)^        run: (.*?)(?=^      - |\Z)', step) or [None, ''])[1])
    for step in re.split(r'(?m)^      - ', test)[1:]
]
skill_tests = ['agent-skills', 'memory-staleness', 'merge-gate-check', 'nicely-hosts', 'coord-hooks']
for mac, label in (('false', 'skills-only PR'), ('true', 'normal PR')):
    ran = [n for cond, run in steps if truthy(cond, mac) for n in re.findall(r'tests/([\w-]+)\.sh', run)]
    bootstrap = any(truthy(cond, mac) and 'mise run test' in run for cond, run in steps)
    for name in skill_tests:
        want = 1 if mac == 'false' or name == 'merge-gate-check' else 0
        if ran.count(name) != want:
            failures.append(f'{label}: Linux job runs {name} {ran.count(name)}x, want {want}')
    if bootstrap != (mac == 'true'):
        failures.append(f'{label}: bootstrap test ran={bootstrap}')
    if truthy(field(macos, 'if'), mac) != (mac == 'true'):
        failures.append(f'{label}: test-macos if resolves wrongly')
if not truthy(field(macos, 'if'), ''):
    failures.append('test-macos must run when scope produced no output')

if not re.search(
    r"(?ms)^concurrency:\n  group: \$\{\{ github\.workflow \}\}-\$\{\{ github\.event\.pull_request\.number \|\| github\.sha \}\}\n"
    r"  cancel-in-progress: \$\{\{ github\.event_name == 'pull_request' \}\}$",
    workflow,
):
    failures.append('workflow concurrency is not the per-PR cancel-in-progress group')

if failures:
    sys.exit('FAIL: ' + '\nFAIL: '.join(failures))
print('PASS: workflow gates test-macos on scope, shifts skill tests to Linux, cancels superseded PR runs')
PY

if command -v actionlint >/dev/null && actionlint -version >/dev/null 2>&1; then
    actionlint "$WORKFLOW"
fi
