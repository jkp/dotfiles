#!/bin/bash
# Exercise the deployed CLIs against a fake shared verdict store.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$HERE/dot_agents/skills/jamie-merge-gate"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/xdg"
beads="$HOME/coord-beads"
workspace() { mkdir -p "$1/.beads" && printf '{}' >"$1/.beads/metadata.json"; } # a minimal bd workspace
workspace "$beads"
mkdir -p "$WORK/bin" "$WORK/fakebin"
# The tools find the tracker in a one-line file rendered from the same data as coord's config.
dir_file="$XDG_CONFIG_HOME/jamie-merge-gate/beads-dir"
mkdir -p "$(dirname "$dir_file")"
printf '~/coord-beads\n' >"$dir_file"
ln -s "$HERE/tests/fixtures/fake-bd-verdicts" "$WORK/fakebin/bd"
export PATH="$WORK/fakebin:$PATH"
for tool in check-verdict record-verdict init-verdict-store; do
    ln -s "$SKILL/executable_$tool" "$WORK/bin/$tool"
done
log="$WORK/log.md"
head=0123456789abcdef0123456789abcdef01234567
other=abcdef0123456789abcdef0123456789abcdef01
checker=("$WORK/bin/check-verdict" --repo example/repo --pr 42 --head "$head")
record() { "$WORK/bin/record-verdict" --repo "${1:-example/repo}" "${@:2}" >"$WORK/record-out" 2>&1; }
reset_store() { # an empty, initialised store (init-verdict-store itself is tested below)
    printf '{"rows": [], "triggers": []}' >"$beads/fake-verdicts.json"
}
# The complete records check-verdict would judge, read back through the store module.
stored() {
    /usr/bin/python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import verdict_store; sys.stdout.write("".join(verdict_store.read(sys.argv[2])))' \
        "$SKILL" "${1:-example/repo}"
}
record_count() {
    /usr/bin/python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import verdict_store; print(len(verdict_store.read("example/repo")))' "$SKILL"
}

run() {
    local label="$1" want="$2" status=0
    shift 2
    if [[ -z "${KEEP_STORE:-}" ]]; then
        # Each case's log is one recorded entry in an otherwise empty store.
        reset_store
        record <"$log" || fail "$label: record-verdict failed: $(cat "$WORK/record-out")"
    fi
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

reset_store
KEEP_STORE=1 run "a repository with no recorded entries has no verdict" 1
reports 'No verdict section'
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

# --- The shared store: append-only records, the newest deciding --------------------
fail_verdict() { sed 's/\*\*PASS\*\*/**ESCALATE**/' "$WORK/complete"; }

reset_store
record <"$WORK/complete" || fail "recording a complete entry failed: $(cat "$WORK/record-out")"
[[ "$(wc -l <"$WORK/record-out")" -eq 1 ]] || fail "record-verdict should report in one line: $(cat "$WORK/record-out")"
KEEP_STORE=1 run "a recorded PASS entry admits its PR and head" 0
fail_verdict | record || fail "recording a FAIL entry failed"
KEEP_STORE=1 run "a later FAIL entry supersedes an earlier PASS" 1
reports Verdict
record <"$WORK/complete" || fail "recording a re-gate failed"
KEEP_STORE=1 run "a later PASS entry supersedes an earlier FAIL" 0
sed 's/example\/repo#42/example\/repo#43/' "$WORK/complete" | sed 's/\*\*PASS\*\*/**ESCALATE**/' | record \
    || fail "recording another PR's entry failed"
KEEP_STORE=1 run "a newer record for another PR does not affect this one" 0

# Each record is judged on its own: records never combine.
reset_store
sed '/^- Verdict:/d' "$WORK/complete" | record || fail "recording an entry without a verdict failed"
printf -- '- Verdict: **PASS**\n' | record || fail "recording a bare verdict line failed"
KEEP_STORE=1 run "a headingless record cannot complete an earlier record" 1
reports Verdict
reset_store
{ cat "$WORK/complete"; printf '\n```text\nunclosed example\n'; } | record || fail "recording an unclosed fence failed"
fail_verdict | record || fail "recording an escalation failed"
KEEP_STORE=1 run "an unclosed fence in an older record cannot hide a newer escalation" 1
reports Verdict

# Line endings: as when the checker read a file in text mode, CR and CRLF end lines.
reset_store
record <"$WORK/complete" || fail "recording a complete entry failed"
fail_verdict | tr '\n' '\r' | record || fail "recording a bare-CR escalation failed"
KEEP_STORE=1 run "a newer escalation with bare CR line endings supersedes a PASS" 1
reports Verdict
reset_store
{ sed '/^- Verdict:/d' "$WORK/complete"; printf '##\n- Verdict: **PASS**\n'; } | awk '{ printf "%s\r\n", $0 }' | record \
    || fail "recording a CRLF entry failed"
KEEP_STORE=1 run "an empty heading ends a CRLF section, so the PASS after it does not count" 1
reports Verdict

# Seed rows directly, as concurrent or crashed writers would leave them.
eid() { printf '%032x' "$1"; }
seed() { # seed <entry-number chunk last seq|- legacy body-file>...
    /usr/bin/python3 - "$beads/fake-verdicts.json" "$@" <<'PY2'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
state = json.loads(path.read_text())
for entry, chunk, last, seq, legacy, body in zip(*[iter(sys.argv[2:])] * 6):
    state["rows"].append({"id": len(state["rows"]) + 1, "repo": "example/repo", "entry": f"{int(entry):032x}",
                          "chunk": int(chunk), "last": int(last), "seq": None if seq == "-" else int(seq),
                          "legacy": int(legacy), "recorded_host": "seed", "body": pathlib.Path(body).read_text()})
path.write_text(json.dumps(state))
PY2
}
seed_raw() { # seed_raw <row JSON>: a row exactly as given
    /usr/bin/python3 - "$beads/fake-verdicts.json" "$1" <<'PY2'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
state = json.loads(path.read_text())
row = {"id": len(state["rows"]) + 1, "repo": "example/repo", "recorded_host": "seed"}
row.update(json.loads(sys.argv[2]))
state["rows"].append({key: value for key, value in row.items() if value != "<absent>"})
path.write_text(json.dumps(state))
PY2
}
head -n 5 "$WORK/complete" >"$WORK/pass-0"; tail -n +6 "$WORK/complete" >"$WORK/pass-1"
fail_verdict | head -n 5 >"$WORK/fail-0"; fail_verdict | tail -n +6 >"$WORK/fail-1"
reset_store
seed 1 0 0 - 0 "$WORK/pass-0" 2 0 0 - 0 "$WORK/fail-0" 2 1 1 2 0 "$WORK/fail-1" 1 1 1 1 0 "$WORK/pass-1"
KEEP_STORE=1 run "commit order (seq), not row id, decides: the FAIL committed last" 1
reports Verdict
reset_store
seed 2 0 0 - 0 "$WORK/fail-0" 1 0 0 - 0 "$WORK/pass-0" 1 1 1 2 0 "$WORK/pass-1" 2 1 1 1 0 "$WORK/fail-1"
KEEP_STORE=1 run "commit order (seq), not row id, decides: the PASS committed last" 0
reset_store
record <"$WORK/complete" || fail "recording a complete entry failed"
fail_verdict >"$WORK/fail-whole"
seed 3 0 0 - 0 "$WORK/fail-0" 4 0 0 - 0 "$WORK/fail-0" 4 2 0 - 0 "$WORK/fail-1" 5 0 0 - 0 "$WORK/fail-whole"
KEEP_STORE=1 run "unfinished entries (no final chunk, with or without gaps) are ignored" 0

# A finalised record that is not exactly chunks 0..n-1 is corruption: never fall back to an older PASS.
corrupt() { # corrupt <label> <entry-number> <seed args...>
    local label="$1" number="$2" status=0
    shift 2
    reset_store
    record <"$WORK/complete" || fail "recording a complete entry failed"
    seed "$@"
    "${checker[@]}" >"$WORK/out" 2>"$WORK/err" || status=$?
    [[ "$status" -eq 2 ]] || fail "$label: expected exit 2, got $status: $(cat "$WORK/out" "$WORK/err")"
    [[ "$(wc -l <"$WORK/out")" -eq 1 && ! -s "$WORK/err" ]] || fail "$label: expected one stdout line only: $(cat "$WORK/out" "$WORK/err")"
    grep -q 'example/repo' "$WORK/out" && grep -q "$(eid "$number")" "$WORK/out" \
        || fail "$label: the diagnostic must name the repository and entry: $(cat "$WORK/out")"
    echo "PASS: fails closed on $label"
}
corrupt "a final chunk whose earlier chunks are missing" 6 6 2 1 90 0 "$WORK/fail-whole"
corrupt "a final chunk after a gap" 6 6 0 0 - 0 "$WORK/fail-0" 6 2 1 90 0 "$WORK/fail-1"
corrupt "two final chunks in one record" 6 6 0 1 90 0 "$WORK/fail-0" 6 1 1 91 0 "$WORK/fail-1"
corrupt "a final flag before the last chunk" 6 6 0 1 90 0 "$WORK/fail-0" 6 1 0 - 0 "$WORK/fail-1"
: >"$WORK/empty"
corrupt "an empty chunk in a record" 8 8 0 0 - 0 "$WORK/empty" 8 1 1 92 0 "$WORK/fail-1"
corrupt "two records sharing a sequence number" 7 6 0 1 90 0 "$WORK/fail-whole" 7 0 1 90 0 "$WORK/pass-0"

# A writer that loses the race for the next sequence number retries; one that keeps losing records nothing.
reset_store
FAKE_BD_CONFLICTS=2 record <"$WORK/complete" || fail "a writer did not retry past conflicts: $(cat "$WORK/record-out")"
KEEP_STORE=1 run "a writer retries past sequence conflicts" 0
status=0
fail_verdict | FAKE_BD_CONFLICTS=1000 record || status=$?
[[ "$status" == 2 && -s "$WORK/record-out" ]] || fail "a writer that never wins the sequence must report nothing written (exit 2): $status $(cat "$WORK/record-out")"
KEEP_STORE=1 run "a writer that runs out of retries records nothing complete" 0

# A final chunk that commits but loses its reply is resolved by reading the entry back.
reset_store
FAKE_BD_LOST_REPLY=1 record <"$WORK/complete" \
    || fail "a committed record whose reply was lost must be reported as recorded: $(cat "$WORK/record-out")"
[[ "$(record_count)" == 1 ]] || fail "a lost reply must leave exactly one record"
KEEP_STORE=1 run "a record whose reply was lost admits" 0
# If the read-back fails too, the outcome is unknown: a distinct exit status naming the entry.
reset_store
status=0
FAKE_BD_LOST_REPLY=down record <"$WORK/complete" || status=$?
rm -f "$beads/fake-down"
[[ "$status" == 3 ]] || fail "an unknown write outcome must exit 3, got $status: $(cat "$WORK/record-out")"
[[ "$(wc -l <"$WORK/record-out")" -eq 1 ]] || fail "an unknown outcome must be one line: $(cat "$WORK/record-out")"
unknown_entry="$(grep -oE '[0-9a-f]{32}' "$WORK/record-out" | head -1 || true)"
/usr/bin/python3 - "$beads/fake-verdicts.json" "$unknown_entry" <<'PY' || fail "the unknown-outcome line must name the entry that was written: $(cat "$WORK/record-out")"
import json, sys
rows = json.load(open(sys.argv[1]))["rows"]
assert sys.argv[2] and any(row["entry"] == sys.argv[2] and row["last"] for row in rows)
PY
echo "PASS: an unknown write outcome exits 3 and names its entry"

# A receipt that does not confirm exactly one row is resolved by reading back, never reported as unwritten.
for receipt in '{}' '{"rows_affected": true}' '{"rows_affected": "1"}' 'not json'; do
    reset_store
    FAKE_BD_RECEIPT="$receipt" record <"$WORK/complete" \
        || fail "a committed record with the receipt $receipt must be reported as recorded: $(cat "$WORK/record-out")"
    [[ "$(record_count)" == 1 ]] || fail "the receipt $receipt must leave exactly one record"
    echo "PASS: a committed record with the receipt $receipt is reported as recorded"
done
# A dropped connection before the commit may still commit later: unknown, not unwritten, and no blind retry.
reset_store
status=0
FAKE_BD_LOST_REPLY=absent record <"$WORK/complete" || status=$?
[[ "$status" == 3 ]] || fail "a dropped final write with nothing on read-back must exit 3, got $status: $(cat "$WORK/record-out")"
[[ "$(record_count)" == 0 ]] || fail "a dropped final write must not be retried into a record"
echo "PASS: a dropped final write is an unknown outcome"
# A server refusal is definite: nothing written, exit 2.
reset_store
status=0
FAKE_BD_REFUSE_FINAL=1 record <"$WORK/complete" || status=$?
[[ "$status" == 2 ]] || fail "a refused final write must exit 2, got $status: $(cat "$WORK/record-out")"
echo "PASS: a refused final write reports nothing written"
# Only a recognised refusal with a failing exit means "not written"; any other error reply is read back.
for reply in '{"error": null}:1' '{"error": ""}:1' '{"error": 7}:1' '{"error": "something unrecognised"}:1' \
    '{"error": "exec error: lost the connection"}:1' '{"rows_affected": 1, "schema_version": 1}:1' \
    '{"error": "exec error: Error 1105 (HY000): contradicts a successful exit"}:0'; do
    reset_store
    FAKE_BD_RECEIPT="${reply%:*}" FAKE_BD_RECEIPT_STATUS="${reply##*:}" record <"$WORK/complete" \
        || fail "a committed record with the reply $reply must be reported as recorded: $(cat "$WORK/record-out")"
    [[ "$(record_count)" == 1 ]] || fail "the reply $reply must leave exactly one record"
    echo "PASS: a committed record with the reply $reply is reported as recorded"
done
# The reviewer's sequence: a committed PASS with a garbled reply, then an escalation. GATE.md says to record
# again after exit 2, so a wrong exit 2 would let the retried PASS override the escalation.
reset_store
status=0
FAKE_BD_RECEIPT='{"error": null}' FAKE_BD_RECEIPT_STATUS=1 record <"$WORK/complete" || status=$?
KEEP_STORE=1 run "a PASS whose reply was garbled admits" 0
fail_verdict | record || fail "recording the escalation failed: $(cat "$WORK/record-out")"
KEEP_STORE=1 run "the later escalation denies" 1
if [[ "$status" == 2 ]]; then
    record <"$WORK/complete" || fail "re-recording the PASS failed"
fi
KEEP_STORE=1 run "a garbled reply never leads to a retried PASS overriding a later escalation" 1
# A different body under the writer's own entry id is not its record.
reset_store
status=0
FAKE_BD_LOST_REPLY=foreign record <"$WORK/complete" || status=$?
[[ "$status" == 2 ]] || fail "a foreign body under the writer's entry id must exit 2, got $status: $(cat "$WORK/record-out")"
grep -qE '[0-9a-f]{32}' "$WORK/record-out" || fail "the conflict must name the entry: $(cat "$WORK/record-out")"
echo "PASS: a foreign row under the writer's entry id is a conflict, not a success"
# Malformed read-back rows never count as a written record.
for readback in dup bool float; do
    reset_store
    status=0
    FAKE_BD_LOST_REPLY=1 FAKE_BD_READBACK="$readback" record <"$WORK/complete" || status=$?
    [[ "$status" == 3 ]] || fail "a $readback read-back must be an unknown outcome (exit 3), got $status: $(cat "$WORK/record-out")"
    echo "PASS: a $readback read-back is an unknown outcome"
done

# Malformed rows fail closed, with one line and no traceback.
malformed() { # malformed <label> <row JSON>
    local status=0
    reset_store
    record <"$WORK/complete" || fail "recording a complete entry failed"
    seed_raw "$2"
    "${checker[@]}" >"$WORK/out" 2>"$WORK/err" || status=$?
    [[ "$status" -eq 2 ]] || fail "$1: expected exit 2, got $status: $(cat "$WORK/out" "$WORK/err")"
    [[ "$(wc -l <"$WORK/out")" -eq 1 && ! -s "$WORK/err" ]] || fail "$1: expected one stdout line only: $(cat "$WORK/out" "$WORK/err")"
    echo "PASS: fails closed on $1"
}
e="$(eid 77)"
ok_last='"chunk": 0, "last": 1, "seq": 50, "legacy": 0, "body": "x\n"'
malformed "a last flag of 2" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 2, \"seq\": 50, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a last flag given as text" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": \"1\", \"seq\": 50, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a row without an entry" "{\"entry\": \"<absent>\", $ok_last}"
malformed "an entry that is not 32 hex" "{\"entry\": \"not-hex\", $ok_last}"
malformed "a negative chunk" "{\"entry\": \"$e\", \"chunk\": -1, \"last\": 1, \"seq\": 50, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a sequence on a non-final chunk" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 0, \"seq\": 50, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a final chunk without a sequence" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 1, \"seq\": null, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a body that is not text" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 1, \"seq\": 50, \"legacy\": 0, \"body\": 7}"
malformed "a row without a seq" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 0, \"seq\": \"<absent>\", \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "a row without a chunk" "{\"entry\": \"$e\", \"chunk\": \"<absent>\", \"last\": 1, \"seq\": 50, \"legacy\": 0, \"body\": \"x\\n\"}"
malformed "an empty body" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 1, \"seq\": 50, \"legacy\": 0, \"body\": \"\"}"
malformed "a blank body" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 1, \"seq\": 50, \"legacy\": 0, \"body\": \" \\n\"}"
malformed "a legacy flag of 3" "{\"entry\": \"$e\", \"chunk\": 0, \"last\": 1, \"seq\": 50, \"legacy\": 3, \"body\": \"x\\n\"}"

# Entries larger than one argument round-trip exactly (the fake bd refuses >128 KiB arguments).
{
    sed '/^- Verdict:/d' "$WORK/complete"
    for i in $(seq 1 4500); do printf -- '- Reason: filler line %05d for a large verdict entry with padding text\n' "$i"; done
    printf -- '- Verdict: **PASS**\n'
} >"$WORK/large"
reset_store
record <"$WORK/large" || fail "recording a large entry failed: $(cat "$WORK/record-out")"
[[ "$(wc -c <"$WORK/large")" -gt 300000 ]] || fail "large fixture is too small"
cmp -s "$WORK/large" <(stored) || fail "a large entry did not round-trip"
KEEP_STORE=1 run "a multi-hundred-KB entry round-trips and admits" 0

{
    cat "$WORK/complete"
    printf -- '- Reason: '
    for i in $(seq 1 30000); do printf 'é🙂x'; done
    printf '\n'
} >"$WORK/long-line"
reset_store
record <"$WORK/long-line" || fail "recording a long line failed: $(cat "$WORK/record-out")"
cmp -s "$WORK/long-line" <(stored) || fail "a line longer than one chunk did not round-trip"
echo "PASS: a single line longer than one chunk round-trips at character boundaries"

printf '%s\n' "## quoting 'single' \"double\" back\\slash \\\\ \\' X'41' 0x41 \`tick\` ; -- comment" \
    'naïve café, Ωmega, 🙂🚀, 中文' 'tab	here' >"$WORK/escapes"
printf 'crlf line\r\nlast line without newline' >>"$WORK/escapes"
reset_store
record <"$WORK/escapes" || fail "recording awkward text failed: $(cat "$WORK/record-out")"
cmp -s <(cat "$WORK/escapes"; printf '\n') <(stored) || fail "quotes, backslashes, hex-like text, CRLF or non-ASCII did not round-trip"
echo "PASS: quotes, backslashes, hex-like text, CRLF and non-ASCII round-trip; a missing final newline gains one"

reset_store
printf '## example/repo#41\n- Verdict: **ESCALATE**' | record || fail "recording without a final newline failed"
record <"$WORK/complete" || fail "recording after an unterminated entry failed"
KEEP_STORE=1 run "an entry stored without a final newline does not swallow the next heading" 0

# record-verdict refuses what it cannot store faithfully, and stores nothing.
reset_store
refuses() { # refuses <label> <repo> < input
    local status=0
    record "$2" || status=$?
    [[ "$status" -ne 0 ]] || fail "$1: record-verdict accepted it"
    [[ -s "$WORK/record-out" ]] || fail "$1: no explanation"
    [[ -z "$(stored)" ]] || fail "$1: something was stored"
    echo "PASS: record-verdict refuses $1"
}
refuses "empty input" example/repo </dev/null
printf ' \n\t\n' | refuses "whitespace-only input" example/repo
printf '## example/repo#42\n\xff\xfe broken\n' | refuses "invalid UTF-8" example/repo
refuses "a malformed --repo" 'not a repo' <"$WORK/complete"
refuses "a --repo with a path" '../etc/passwd' <"$WORK/complete"

reset_store
record Example/Repo <"$WORK/complete" || fail "recording under a mixed-case repository failed"
KEEP_STORE=1 run "repository names match case-insensitively" 0

# Fail closed: no store, no admission, even with a valid PASS recorded.
reset_store
record <"$WORK/complete" || fail "recording a complete entry failed"
closed() { # closed <label> <stdout pattern> [env...]
    local label="$1" pattern="$2" status=0
    shift 2
    env "$@" "${checker[@]}" >"$WORK/out" 2>"$WORK/err" || status=$?
    [[ "$status" -eq 2 ]] || fail "$label: expected exit 2, got $status: $(cat "$WORK/out" "$WORK/err")"
    [[ "$(wc -l <"$WORK/out")" -eq 1 ]] || fail "$label: expected one stdout line: $(cat "$WORK/out")"
    grep -qiE "$pattern" "$WORK/out" || fail "$label: diagnostic does not explain the failure: $(cat "$WORK/out")"
    local rstatus=0
    env "$@" "$WORK/bin/record-verdict" --repo example/repo <"$WORK/complete" >"$WORK/out" 2>"$WORK/err" || rstatus=$?
    [[ "$rstatus" -ne 0 && -s "$WORK/out" ]] || fail "$label: record-verdict did not fail with an explanation"
    echo "PASS: fails closed when $label"
}
nobd="$WORK/nobd"
mkdir -p "$nobd"
ln -s /usr/bin/python3 "$nobd/python3"
closed "bd is missing" 'bd' PATH="$nobd"
closed "bd cannot reach the server" 'unreachable' FAKE_BD_MODE=down
closed "bd reports an error" 'refused the query' FAKE_BD_MODE=error
closed "bd prints non-JSON" 'json' FAKE_BD_MODE=garbage
closed "bd returns an unexpected shape" 'unexpected|shape' FAKE_BD_MODE=shape
closed "bd warns before it fails" 'real cause' FAKE_BD_MODE=warned
closed "bd prints a long footer after its error" 'real cause' FAKE_BD_MODE=footer
closed "bd fails with a huge message" 'error' FAKE_BD_MODE=noisy
FAKE_BD_MODE=noisy "${checker[@]}" >"$WORK/out" 2>&1 || true
[[ "$(wc -c <"$WORK/out")" -le 1536 ]] || fail "a huge bd message must stay within coord's 1536-byte stdout cap: $(wc -c <"$WORK/out") bytes"
# The tracker file: one plain absolute or ~/ path, else fail closed.
tracker_file() { # tracker_file <name> <content>: an XDG config dir whose tracker file holds exactly <content>
    mkdir -p "$WORK/xdg-$1/jamie-merge-gate"
    printf '%s' "$2" >"$WORK/xdg-$1/jamie-merge-gate/beads-dir"
}
mkdir -p "$WORK/xdg-missing"
closed "the tracker file is missing" "$WORK/xdg-missing" XDG_CONFIG_HOME="$WORK/xdg-missing"
workspace "$HOME/elsewhere"
tracker_file elsewhere $'~/elsewhere\n'
closed "the tracker file names another workspace" 'not found' XDG_CONFIG_HOME="$WORK/xdg-elsewhere"
n=0
for bad in '' $'\n' $'~/coord-beads\n~/elsewhere\n' $'~/coord-beads\n\n' $'~/coord-beads\r\n' 'coord-beads' \
    '~//coord-beads' "/abs//coord-beads" '~/a/./coord-beads' '~/a/../coord-beads' '~/coord-beads/..' \
    $'~/coord\tbeads' '~' $'~/coord\xc2\x85beads' $'~/coord\xc2\x9bbeads' $'~/coord\xe2\x80\xa8beads'; do
    n=$((n + 1))
    tracker_file "bad$n" "$bad"
    closed "the tracker file holds $(printf '%q' "$bad")" "$WORK/xdg-bad$n" XDG_CONFIG_HOME="$WORK/xdg-bad$n"
done
# bd -C walks up to a parent tracker, so the named directory must itself hold .beads.
mkdir -p "$beads/sub"
reset_store
record <"$WORK/complete" || fail "recording the parent's PASS failed: $(cat "$WORK/record-out")"
tracker_file sub $'~/coord-beads/sub\n'
closed "the tracker file names a subdirectory of a tracker" 'coord-beads/sub.*\.beads' XDG_CONFIG_HOME="$WORK/xdg-sub"
# bd also skips a .beads without its metadata.json and walks on to the parent.
mkdir -p "$beads/empty/.beads"
tracker_file empty $'~/coord-beads/empty\n'
closed "the tracker file names a directory with an empty .beads" 'coord-beads/empty.*metadata\.json' XDG_CONFIG_HOME="$WORK/xdg-empty"
KEEP_STORE=1 run "the tracker directory itself is accepted" 0
tracker_file absolute "$beads"
XDG_CONFIG_HOME="$WORK/xdg-absolute" KEEP_STORE=1 run "an absolute path without a final newline selects the same store" 0
tracker_file trailing $'~/coord-beads/\n'
XDG_CONFIG_HOME="$WORK/xdg-trailing" KEEP_STORE=1 run "a trailing slash selects the same store" 0
XDG_CONFIG_HOME= HOME="$WORK/home" KEEP_STORE=1 run "an empty XDG_CONFIG_HOME means ~/.config" 2
grep -q "$WORK/home/.config" "$WORK/out" || fail "an empty XDG_CONFIG_HOME must look under ~/.config: $(cat "$WORK/out")"

# One invocation writes to one store, even if the tracker file changes mid-write.
workspace "$HOME/swapped"
printf '{"rows": [], "triggers": []}' >"$HOME/swapped/fake-verdicts.json"
reset_store
FAKE_BD_SWAP_FILE="$dir_file" FAKE_BD_SWAP_TO=$'~/swapped\n' record <"$WORK/large" \
    || fail "recording while the tracker file changes failed: $(cat "$WORK/record-out")"
printf '~/coord-beads\n' >"$dir_file"
[[ "$(record_count)" == 1 ]] || fail "the record did not land whole in the store resolved at the start"
grep -q '"rows": \[\]' "$HOME/swapped/fake-verdicts.json" || fail "chunks leaked into the store named mid-write"
echo "PASS: a write stays in the store resolved when it started"

# ... and in the directory resolved then, even if a symlink in its path is retargeted mid-write.
for store in store-a store-b; do
    workspace "$HOME/$store"
    printf '{"rows": [], "triggers": []}' >"$HOME/$store/fake-verdicts.json"
done
ln -s "$HOME/store-a" "$HOME/store-link"
printf '~/store-link\n' >"$dir_file"
FAKE_BD_SWAP_LINK="$HOME/store-link" FAKE_BD_SWAP_TO="$HOME/store-b" record <"$WORK/large" \
    || fail "recording while a symlink is retargeted failed: $(cat "$WORK/record-out")"
printf '~/store-a\n' >"$dir_file"
[[ "$(record_count)" == 1 ]] || fail "the record did not land whole in the directory resolved at the start"
grep -q '"rows": \[\]' "$HOME/store-b/fake-verdicts.json" || fail "chunks leaked into the symlink's new target"
printf '~/coord-beads\n' >"$dir_file"
echo "PASS: a write stays in the physical directory resolved when it started"

# ... and in the physical .beads resolved then, even if the .beads symlink itself is retargeted mid-write.
for store in real-a real-b; do
    workspace "$HOME/$store"
    printf '{"rows": [], "triggers": []}' >"$HOME/$store/fake-verdicts.json"
done
mkdir -p "$HOME/linked"
ln -s "$HOME/real-a/.beads" "$HOME/linked/.beads"
printf '~/linked\n' >"$dir_file"
FAKE_BD_SWAP_LINK="$HOME/linked/.beads" FAKE_BD_SWAP_TO="$HOME/real-b/.beads" record <"$WORK/large" \
    || fail "recording while the .beads symlink is retargeted failed: $(cat "$WORK/record-out")"
printf '~/real-a\n' >"$dir_file"
[[ "$(record_count)" == 1 ]] || fail "the record did not land whole in the .beads resolved at the start"
grep -q '"rows": \[\]' "$HOME/real-b/fake-verdicts.json" || fail "chunks leaked into the .beads symlink's new target"
printf '~/coord-beads\n' >"$dir_file"
echo "PASS: a write stays in the physical .beads resolved when it started"

# check-verdict reads with bd --readonly, which skips bd's startup maintenance; recording stays writable.
reset_store
FAKE_BD_CALL_LOG="$WORK/record-calls" record <"$WORK/complete" || fail "recording failed: $(cat "$WORK/record-out")"
! grep -q '^readonly' "$WORK/record-calls" || fail "record-verdict must not use --readonly: $(cat "$WORK/record-calls")"
FAKE_BD_CALL_LOG="$WORK/check-calls" KEEP_STORE=1 run "check-verdict admits through a read-only bd call" 0
[[ "$(cat "$WORK/check-calls")" == "readonly SELECT" ]] \
    || fail "check-verdict must make exactly one read-only SELECT: $(cat "$WORK/check-calls")"
echo "PASS: check-verdict makes one read-only SELECT"

# bd's own settings from the caller never redirect the store; credentials still pass.
KEEP_STORE=1 BD_JSON_ENVELOPE=1 BEADS_DIR="$WORK/elsewhere" run "the caller's BD_/BEADS_ settings are ignored" 0

# init-verdict-store is idempotent.
rm -f "$beads/fake-verdicts.json"
"$WORK/bin/init-verdict-store" >"$WORK/out" || fail "first init failed: $(cat "$WORK/out")"
"$WORK/bin/init-verdict-store" >"$WORK/out" || fail "second init failed: $(cat "$WORK/out")"
record <"$WORK/complete" || fail "recording after init failed"
KEEP_STORE=1 run "init-verdict-store runs twice and the store then works" 0

# Migration: legacy logs import as legacy records, which never outrank a recorded verdict.
{
    printf '# Merge-gate log\n\nPASS verdicts since last sample: 3\n\n'
    fail_verdict
    printf '\n'
    sed 's/example\/repo#42/example\/repo#43/' "$WORK/complete"
    printf '\n'
    cat "$WORK/complete"
    printf '\n## example/repo#44\n- Head: %s\n- Verdict: **ESCALATE**\n' "$other"
} >"$WORK/legacy.md"
ln -s "$WORK/legacy.md" "$WORK/legacy-link.md"
reset_store
record example/repo --legacy <"$WORK/legacy-link.md" || fail "importing a legacy log through a symlink failed: $(cat "$WORK/record-out")"
cmp -s "$WORK/legacy.md" <(stored) || fail "the legacy log was not imported verbatim"
KEEP_STORE=1 run "an imported legacy log admits its latest PASS" 0
KEEP_STORE=1 run "an imported legacy log keeps its other PRs' verdicts" 0 --pr 43
KEEP_STORE=1 run "an imported legacy log keeps its escalations" 1 --pr 44 --head "$other"
reports R2 R3 R4 R5 R6 R7 Never-auto Tier 'Worst credible failure' Detection 'Verification budget' 'Scope-growth trigger' Rollback Verdict
before="$(record_count)"
record example/repo --legacy <"$WORK/legacy.md" || fail "replaying the legacy log failed: $(cat "$WORK/record-out")"
[[ "$(record_count)" == "$before" ]] || fail "replaying an identical legacy log stored another record"
KEEP_STORE=1 run "replaying an identical legacy log is a no-op" 0
{ cat "$WORK/legacy.md"; printf '\n'; fail_verdict; } >"$WORK/legacy-grown.md"
record example/repo --legacy <"$WORK/legacy-grown.md" || fail "re-importing the grown legacy log failed"
KEEP_STORE=1 run "re-importing the whole grown legacy log supersedes the earlier import" 1
reports Verdict

# Two importers of the same file: the one that loses the race reports the import, not an error.
reset_store
record example/repo --legacy <"$WORK/legacy.md" || fail "importing the legacy log failed"
before="$(record_count)"
FAKE_BD_STALE_READS=1 record example/repo --legacy <"$WORK/legacy.md" \
    || fail "a concurrent identical import must succeed as already imported: $(cat "$WORK/record-out")"
[[ "$(record_count)" == "$before" ]] || fail "a concurrent identical import stored another record"
echo "PASS: a concurrent identical legacy import succeeds without writing"
reset_store
status=0
FAKE_BD_CONFLICTS=1000 record example/repo --legacy <"$WORK/large" || status=$?
[[ "$status" -ne 0 ]] || fail "an import that cannot finalise must fail"
status=0
FAKE_BD_STALE_READS=1 record example/repo --legacy <"$WORK/large" || status=$?
[[ "$status" -ne 0 && -s "$WORK/record-out" ]] || fail "a collision with an unfinished import must fail with an explanation"
record example/repo --legacy <"$WORK/large" || fail "resuming an interrupted legacy import failed: $(cat "$WORK/record-out")"
KEEP_STORE=1 run "an interrupted legacy import resumes and then admits" 0
reset_store
record example/repo --legacy <"$WORK/legacy.md" || fail "importing the legacy log failed"

# A newer live escalation survives any legacy replay.
fail_verdict | record || fail "recording a live escalation failed"
KEEP_STORE=1 run "a live escalation supersedes the imported PASS" 1
reports Verdict
record example/repo --legacy <"$WORK/legacy.md" || fail "replaying the legacy log failed"
KEEP_STORE=1 run "replaying the legacy log after a live escalation stays denied" 1
reports Verdict
cat "$WORK/complete" "$WORK/complete" | record example/repo --legacy || fail "importing a new legacy log failed"
KEEP_STORE=1 run "a legacy import made after a live record still loses to it" 1
reports Verdict

# A replay is skipped only if the rows under its entry id hold exactly its text, for its repo, as legacy.
fail_verdict >"$WORK/escalate-legacy.md"
legacy_id="$(/usr/bin/python3 -c 'import hashlib, sys; t = open(sys.argv[1], "rb").read(); t += b"" if t.endswith(b"\n") else b"\n"; print(hashlib.sha256(b"example/repo\0" + t).hexdigest()[:32])' "$WORK/escalate-legacy.md")"
forged() { # forged <repo> <legacy> <body file> <last> <seq>: one row under the snapshot's legacy entry id
    /usr/bin/python3 -c 'import json, sys; print(json.dumps({"entry": sys.argv[1], "repo": sys.argv[2], "legacy": int(sys.argv[3]), "body": open(sys.argv[4]).read(), "chunk": 0, "last": int(sys.argv[5]), "seq": None if sys.argv[6] == "-" else int(sys.argv[6])}))' \
        "$legacy_id" "$@"
}
for variant in "PASS body:example/repo 1 $WORK/complete 1 5" "other repo:other/repo 1 $WORK/escalate-legacy.md 1 5" \
    "live flag:example/repo 0 $WORK/escalate-legacy.md 1 5" "partial chunk:example/repo 1 $WORK/pass-0 0 -"; do
    reset_store
    # shellcheck disable=SC2086 # the variant's fields
    seed_raw "$(forged ${variant#*:})"
    before="$(stored)"
    status=0
    record example/repo --legacy <"$WORK/escalate-legacy.md" || status=$?
    [[ "$status" == 2 ]] || fail "a replay over a forged row (${variant%%:*}) must exit 2, got $status: $(cat "$WORK/record-out")"
    grep -q "$legacy_id" "$WORK/record-out" || fail "the conflict (${variant%%:*}) must name the entry: $(cat "$WORK/record-out")"
    [[ "$(stored)" == "$before" ]] || fail "a replay over a forged row (${variant%%:*}) must write nothing"
    echo "PASS: a legacy replay over a forged row (${variant%%:*}) is refused"
done

# Between legacy records, the later import wins: the grown file, re-imported whole, is judged as the
# old checker read it, even when the earlier snapshot ended inside an open fence.
reset_store
{ cat "$WORK/complete"; printf '\n```text\nan example still being written\n'; } >"$WORK/legacy-snapshot.md"
record example/repo --legacy <"$WORK/legacy-snapshot.md" || fail "importing the snapshot failed"
KEEP_STORE=1 run "a snapshot ending inside an open fence still admits its PASS" 0
{ cat "$WORK/legacy-snapshot.md"; printf '```\n\n'; fail_verdict; } >"$WORK/legacy-later.md"
record example/repo --legacy <"$WORK/legacy-later.md" || fail "re-importing the grown file failed"
KEEP_STORE=1 run "the grown file that closes the fence and escalates denies, as the old checker did" 1
reports Verdict
record example/repo --legacy <"$WORK/legacy-snapshot.md" || fail "replaying the snapshot failed"
KEEP_STORE=1 run "replaying the older snapshot does not outrank the grown file" 1
reports Verdict
