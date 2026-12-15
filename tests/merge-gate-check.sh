#!/bin/bash
# Exercise the deployed CLI against isolated per-repository logs.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$HERE/dot_agents/skills/jamie-merge-gate"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

export XDG_STATE_HOME="$WORK/state"
mkdir -p "$XDG_STATE_HOME/jamie-merge-gate" "$WORK/bin"
ln -s "$SKILL/executable_check-verdict" "$WORK/bin/check-verdict"
log="$XDG_STATE_HOME/jamie-merge-gate/example-repo.md"
head=0123456789abcdef0123456789abcdef01234567
other=abcdef0123456789abcdef0123456789abcdef01
checker=("$WORK/bin/check-verdict" --repo example/repo --pr 42 --head "$head")

run() {
    local label="$1" want="$2" status=0
    shift 2
    "${checker[@]}" "$@" >"$WORK/out" 2>"$WORK/err" || status=$?
    [[ "$status" == "$want" ]] || fail "$label: expected exit $want, got $status: $(cat "$WORK/out" "$WORK/err")"
    if [[ "$want" == 0 ]]; then
        [[ "$(wc -l <"$WORK/out")" -eq 1 ]] || fail "$label: expected a one-line verdict"
    fi
    if [[ "$want" != 2 ]]; then
        [[ ! -s "$WORK/err" ]] || fail "$label: unexpected stderr: $(cat "$WORK/err")"
    fi
    case "$want" in
        1) refusal_case="$label" ;;
        *) echo "PASS: $label" ;;
    esac
}

reports() {
    local item
    for item in "$@"; do
        grep -iEq "$item" "$WORK/out" || fail "expected a diagnostic for $item: $(cat "$WORK/out")"
    done
    [[ "$(wc -l <"$WORK/out")" -eq "$#" ]] || fail "expected $# diagnostics: $(cat "$WORK/out")"
    echo "PASS: $refusal_case"
}

cat >"$WORK/complete" <<EOF
## example/repo#42 (head $head)
- Tier: \`low\`
- Worst credible failure: A broken config prevents startup.
- Detection / recovery: The smoke test checks startup.
- Verification budget: Two files and one smoke test.
- Scope-growth trigger: Any change outside the startup script.
- Rollback: Revert the commit and reapply the config.
- Never-auto classes: clear (no secrets, contracts, or production change)
- Rules: R2 PASS (the existing config remains valid). R3 PASS (only the requested startup script changes).
  - R4: n/a — the script reads no credentials.
  - R5: Pass — startup defaults remain the same.
  - R6: N/A — the PR makes no performance claim.
  - R7: PASS — the existing review routing still applies.
- Verdict: **PASS** (reviewed head)
EOF

cp "$WORK/complete" "$log"
run "complete entry with inline and bullet rules" 0

sed -E '/Never-auto|Rules:|R[4-7]:/d' "$WORK/complete" >"$log"
run "skipped procedure (#110 shape)" 1
reports R2 R3 R4 R5 R6 R7 Never-auto

sed -E '/R[4-7]:/d; s/Rules:.*/Rules: R2–R7 PASS/' "$WORK/complete" >"$log"
run "range without per-rule answers (#100 shape)" 1
reports R2 R3 R4 R5 R6 R7

sed -E '/R[4-7]:/d; s/Rules:.*/Rules: R2 – R7 PASS (the whole range reportedly passes)/' "$WORK/complete" >"$log"
run "spaced range cannot count as the final rule" 1
reports R2 R3 R4 R5 R6 R7

sed -E 's/R4: n\/a .*/R4: n\/a — no auth/' "$WORK/complete" >"$log"
run "rule evidence is too short" 1
reports 'R4.*evidence'

sed -E 's/R2 PASS \([^)]*\)/R2 PASS/' "$WORK/complete" >"$log"
run "inline answer cannot borrow evidence from the next rule" 1
reports 'R2.*evidence'

cp "$WORK/complete" "$log"
printf '\n- R5: FAIL — startup defaults now override the prior config.\n' >>"$log"
run "a failed rule still blocks after a passing answer" 1
reports 'R5.*FAIL'

sed 's/clear (no secrets, contracts, or production change)/hit (the migration deletes production records)/' "$WORK/complete" >"$log"
run "never-auto hit" 1
reports Never-auto

sed 's/clear (no secrets, contracts, or production change)/clear/' "$WORK/complete" >"$log"
run "never-auto clearance needs evidence" 1
reports 'Never-auto.*evidence'

sed 's/`low`/`high`/' "$WORK/complete" >"$log"
run "high tier" 1
reports 'Tier.*high'

sed '/Rollback:/d' "$WORK/complete" >"$log"
run "missing rollback" 1
reports Rollback

sed 's/\*\*PASS\*\*/**CONDITIONAL PASS**/' "$WORK/complete" >"$log"
run "conditional pass" 1
reports Verdict

sed "s/$head/$other/" "$WORK/complete" >"$log"
run "head mismatch" 1
reports 'example/repo#42'

sed 's/example\/repo#42/example\/repo#420/' "$WORK/complete" >"$log"
run "PR number mismatch" 1
reports 'example/repo#42'

{
    cat "$WORK/complete"
    printf '\n### Re-gate\n- PR: example/repo#42\n- Reviewed head: %s\n- Verdict: **ESCALATE**\n' "$head"
} >"$log"
run "later matching subsection supersedes a pass" 1
reports R2 R3 R4 R5 R6 R7 Never-auto Tier 'Worst credible failure' Detection 'Verification budget' 'Scope-growth trigger' Rollback Verdict

cp "$WORK/complete" "$log"
sed '/^## /s/^## /### /' "$WORK/complete" >>"$log"
printf '\n## Unrelated audit\n- Verdict: **ESCALATE**\n' >>"$log"
run "later complete re-gate ends at the next higher heading" 0

sed 's/\*\*PASS\*\*/**APPROVED BY JAMIE**/' "$WORK/complete" >"$log"
run "Jamie approval without a record" 1
reports Approval
printf '\n- Approval: Jamie approved the scope in the recorded decision.\n' >>"$log"
run "Jamie approval with a record" 0

cp "$WORK/complete" "$log"
cp "$SKILL/rules.md" "$WORK/rules.md"
printf '\n### R98: A new rule\n' >>"$WORK/rules.md"
run "new rule from a rules file override" 1 --rules "$WORK/rules.md"
reports R98

run "missing log is an IO error" 2 --log-dir "$WORK/missing"
grep -qi 'example-repo.md' "$WORK/out" "$WORK/err" || fail "missing log diagnostic omits its name"
run "invalid head is a usage error" 2 --head bad
grep -qi 'head' "$WORK/out" "$WORK/err" || fail "invalid head diagnostic omits the argument"
