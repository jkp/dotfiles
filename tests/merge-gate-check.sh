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
## example/repo#42
- Head: $head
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
- Verdict: **PASS**
EOF

cp "$WORK/complete" "$log"
run "complete entry with inline and bullet rules" 0

sed "1s/$/ (head $head, re-gate)/; /^- Head:/d" "$WORK/complete" >"$log"
run "legacy heading with an explicit head" 0

sed "1s/$/ — title (head $head)/" "$WORK/complete" >"$log"
run "heading and Head field naming the same head" 0

sed "1s/$/ — title (head $other)/" "$WORK/complete" >"$log"
run "heading and Head field naming different heads" 1
reports "one PR and one Head"

sed -E '/Never-auto|Rules:|R[4-7]:/d' "$WORK/complete" >"$log"
run "skipped procedure (#110 shape)" 1
reports R2 R3 R4 R5 R6 R7 Never-auto

sed -E '/R[4-7]:/d; s/Rules:.*/Rules: R2–R7 PASS/' "$WORK/complete" >"$log"
run "range without per-rule answers (#100 shape)" 1
reports R2 R3 R4 R5 R6 R7

sed -E '/R[4-7]:/d; s/Rules:.*/Rules: R2 – R7 PASS (the whole range reportedly passes)/' "$WORK/complete" >"$log"
run "spaced range cannot count as the final rule" 1
reports R2 R3 R4 R5 R6 R7

for mention in 'R5 through R7' 'R5-R7' 'R5–R7' 'R5 to R7' 'see R7'; do
    sed '/R7: PASS/d' "$WORK/complete" >"$log"
    printf '\n- Rules: %s n/a (the existing review routing still applies).\n' "$mention" >>"$log"
    run "range or prose cannot answer R7: $mention" 1
    reports 'R7.*missing individual'
done

sed -E '/R7: PASS/d; /Rules:/s/\.$/; see R7 PASS (the existing review routing still applies)./' "$WORK/complete" >"$log"
run "a later prose mention cannot answer R7" 1
reports 'R7.*missing individual'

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

sed "s/$head/$other/" "$WORK/complete" >"$log"
printf '\nThis verdict replaces head %s.\n' "$head" >>"$log"
run "a head mentioned in prose does not inherit the verdict" 1
reports 'example/repo#42'
run "the replacement entry passes for its own head" 0 --head "$other"

{
    head -n 2 "$WORK/complete"
    printf '\n### example/repo#43\n- Head: %s\n' "$other"
    tail -n +3 "$WORK/complete"
} >"$log"
run "an incomplete entry cannot borrow its nested entry's verdict" 1
reports R2 R3 R4 R5 R6 R7 Never-auto Tier 'Worst credible failure' Detection 'Verification budget' 'Scope-growth trigger' Rollback Verdict

{
    cat "$WORK/complete" "$WORK/complete"
    printf '\n- Head: %s\n' "$other"
} >"$log"
run "a later entry with conflicting head fields cannot authorise either head" 1
reports Head
run "a conflicting head field cannot authorise the other head" 1 --head "$other"
reports Head

sed 's/example\/repo#42/example\/repo#420/' "$WORK/complete" >"$log"
run "PR number mismatch" 1
reports 'example/repo#42'

{
    cat "$WORK/complete"
    printf '\n### Re-gate example/repo#42\n- Head: %s\n- Verdict: **ESCALATE**\n' "$head"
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

cp "$log" "$WORK/approval-base"
for receipt in 'yes' 'Jamie approved the scope in the recorded decision' \
    'Jamie approved on 2026-01-08' 'Approved on 2026-01-08 in thread example-decision'; do
    cp "$WORK/approval-base" "$log"
    printf '\n- Approval: %s\n' "$receipt" >>"$log"
    run "Jamie approval needs the approver, date and decision reference: $receipt" 1
    reports Approval
done

sed -e 's/`low`/`high`/' \
    -e 's/clear (no secrets, contracts, or production change)/hit (the migration deletes production records)/' \
    -e 's/R5: Pass/R5: FAIL/' "$WORK/approval-base" >"$WORK/escalated"
printf '\n- Approval: Jamie approved merging %s on 2026-01-08 in thread example-decision\n' "$head" >>"$WORK/escalated"
cp "$WORK/escalated" "$log"
run "recorded Jamie approval authorises a high-tier escalation with a failed rule and never-auto hit" 0

sed -E '/R7: PASS|Never-auto|Rollback:/d; s/(R5: FAIL).*/\1/' "$WORK/escalated" >"$log"
run "Jamie approval still requires every rule and its evidence, never-auto, and the risk profile" 1
reports 'R5.*evidence' 'R7.*missing individual' Never-auto Rollback

cp "$WORK/complete" "$log"
cp "$SKILL/rules.md" "$WORK/rules.md"
printf '\n### R98: A new rule\n' >>"$WORK/rules.md"
run "new rule from a rules file override" 1 --rules "$WORK/rules.md"
reports R98

run "missing log is an IO error" 2 --log-dir "$WORK/missing"
grep -qi 'example-repo.md' "$WORK/out" "$WORK/err" || fail "missing log diagnostic omits its name"
run "invalid head is a usage error" 2 --head bad
grep -qi 'head' "$WORK/out" "$WORK/err" || fail "invalid head diagnostic omits the argument"

printf '#!/bin/sh\necho "untrusted checkout" >&2\nexit 97\n' >"$WORK/bin/python3"
chmod +x "$WORK/bin/python3"
cp "$WORK/complete" "$log"
PATH="$WORK/bin:$PATH" run "checker runs when a checkout Python shim refuses to run" 0

sed '/^- Verdict:/s/$/ (subject to security signoff)/' "$WORK/complete" >"$log"
run "PASS with a condition on the verdict line is refused" 1
reports Verdict

{
    sed '/^- Verdict:/s/$/ (subject to security signoff)/' "$WORK/approval-base"
    sed -n '/^- Approval:/p' "$WORK/escalated"
} >"$log"
run "Jamie approval with a condition on the verdict line is refused even with a valid receipt" 1
reports Verdict

sed 's/^- Verdict:/  - Verdict:/' "$WORK/complete" >"$log"
run "leading whitespace on the verdict line is refused" 1
reports Verdict

cp "$WORK/approval-base" "$log"
printf '\n- Approval: Jamie asked to wait on 2026-01-08 in thread example-decision\n' >>"$log"
run "Jamie's request to wait is refused" 1
reports Approval

sed 's/in thread example-decision$/in thread example-decision after review/' "$WORK/escalated" >"$log"
run "conditional approval in the affirmative form is refused" 1
reports Approval

sed 's/in thread example-decision$/in thread example-decision-pending/' "$WORK/escalated" >"$log"
run "an approval reference is treated as an identifier" 0

sed "s/merging $head/merging $other/" "$WORK/escalated" >"$log"
run "approval for another head is refused" 1
reports Approval

sed "s/merging $head/merging ${head:0:12}/" "$WORK/escalated" >"$log"
run "approval naming only a prefix of the head is refused" 1
reports Approval

sed '/^- Verdict:/d' "$WORK/complete" >"$log"
printf '%s\n' '- Reason: Verdict: **PASS**' >>"$log"
run "a reason cannot supply the verdict" 1
reports Verdict

{
    sed '/^- Verdict:/d' "$WORK/complete"
    printf '%s\t  \n' '- Verdict: **PASS**'
    printf '%s\n' '- Reason: Wait for deploy signoff after merge.'
} >"$log"
run "trailing verdict whitespace is accepted and reasons do not affect the decision" 0
