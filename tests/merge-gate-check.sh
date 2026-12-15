#!/bin/bash
# Exercise the deployed CLIs against a fake shared verdict store.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$HERE/dot_agents/skills/jamie-merge-gate"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# The tools find the store through coord's config, as coord's rendered config names it.
export HOME="$WORK/home" COORD_CONFIG="$WORK/coord.toml"
beads="$HOME/coord-beads"
mkdir -p "$beads" "$WORK/bin" "$WORK/fakebin"
printf '[registry]\nbeads_dir = "~/coord-beads"\n\n[hook]\nmerge_check = ["unused"]\n' >"$COORD_CONFIG"
ln -s "$HERE/tests/fixtures/fake-bd-verdicts" "$WORK/fakebin/bd"
export PATH="$WORK/fakebin:$PATH"
for tool in check-verdict record-verdict init-verdict-store; do
    ln -s "$SKILL/executable_$tool" "$WORK/bin/$tool"
done
log="$WORK/log.md"
head=0123456789abcdef0123456789abcdef01234567
other=abcdef0123456789abcdef0123456789abcdef01
checker=("$WORK/bin/check-verdict" --repo example/repo --pr 42 --head "$head")
record() { "$WORK/bin/record-verdict" --repo "${1:-example/repo}" >"$WORK/record-out" 2>&1; }
reset_store() { # an empty, initialised store (init-verdict-store itself is tested below)
    printf '{"rows": [], "triggers": []}' >"$beads/fake-verdicts.json"
}
# The text check-verdict would judge, read back through the store module.
stored() {
    /usr/bin/python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import verdict_store; sys.stdout.write(verdict_store.read(sys.argv[2]))' \
        "$SKILL" "${1:-example/repo}"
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

# --- The shared store: append-only entries, read in completion order ----------------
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

# Seed chunk rows directly, as concurrent or crashed writers would leave them.
seed() { # seed <entry chunk last file-or-text-of-body>...
    /usr/bin/python3 - "$beads/fake-verdicts.json" "$@" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
state = json.loads(path.read_text())
args = sys.argv[2:]
for entry, chunk, last, body in zip(*[iter(args)] * 4):
    state["rows"].append({"id": len(state["rows"]) + 1, "repo": "example/repo", "entry": entry,
                          "chunk": int(chunk), "last": int(last), "recorded_host": "seed",
                          "body": pathlib.Path(body).read_text()})
path.write_text(json.dumps(state))
PY
}
head -n 5 "$WORK/complete" >"$WORK/pass-0"; tail -n +6 "$WORK/complete" >"$WORK/pass-1"
fail_verdict | head -n 5 >"$WORK/fail-0"; fail_verdict | tail -n +6 >"$WORK/fail-1"
reset_store
seed a 0 0 "$WORK/pass-0" b 0 0 "$WORK/fail-0" b 1 1 "$WORK/fail-1" a 1 1 "$WORK/pass-1"
KEEP_STORE=1 run "interleaved entries resolve by completion: the PASS finished last" 0
reset_store
seed b 0 0 "$WORK/fail-0" a 0 0 "$WORK/pass-0" a 1 1 "$WORK/pass-1" b 1 1 "$WORK/fail-1"
KEEP_STORE=1 run "interleaved entries resolve by completion: the FAIL finished last" 1
reports Verdict
reset_store
record <"$WORK/complete" || fail "recording a complete entry failed"
fail_verdict >"$WORK/fail-whole"
seed crashed 0 0 "$WORK/fail-0" gap 0 0 "$WORK/fail-0" gap 2 1 "$WORK/fail-1" nolast 0 0 "$WORK/fail-whole"
KEEP_STORE=1 run "incomplete entries (crashed writer, missing chunk, no final chunk) are ignored" 0

# Entries larger than one argument round-trip exactly (the fake bd refuses >128 KiB arguments).
{
    sed '/^- Verdict:/d' "$WORK/complete"
    for i in $(seq 1 4500); do printf -- '- Reason: filler line %05d for a large verdict entry with padding text\n' "$i"; done
    printf -- '- Verdict: **PASS**\n'
} >"$WORK/large"
reset_store
record <"$WORK/large" || fail "recording a large entry failed: $(cat "$WORK/record-out")"
[[ "$(stat -f %z "$WORK/large" 2>/dev/null || stat -c %s "$WORK/large")" -gt 300000 ]] || fail "large fixture is too small"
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
closed "coord's config is missing" "$WORK/missing.toml" COORD_CONFIG="$WORK/missing.toml"
printf '[registry]\n# beads_dir = "~/coord-beads"\n[hook]\nbeads_dir = "~/coord-beads"\n' >"$WORK/no-dir.toml"
closed "coord's config has no registry beads_dir" 'beads_dir' COORD_CONFIG="$WORK/no-dir.toml"
printf '[registry]\nbeads_dir = "~/elsewhere"\n' >"$WORK/elsewhere.toml"
mkdir -p "$HOME/elsewhere"
closed "the config names another workspace" 'not found' COORD_CONFIG="$WORK/elsewhere.toml"
# bd's own settings from the caller never redirect the store; credentials still pass.
KEEP_STORE=1 BD_JSON_ENVELOPE=1 BEADS_DIR="$WORK/elsewhere" run "the caller's BD_/BEADS_ settings are ignored" 0

# init-verdict-store is idempotent.
rm -f "$beads/fake-verdicts.json"
"$WORK/bin/init-verdict-store" >"$WORK/out" || fail "first init failed: $(cat "$WORK/out")"
"$WORK/bin/init-verdict-store" >"$WORK/out" || fail "second init failed: $(cat "$WORK/out")"
record <"$WORK/complete" || fail "recording after init failed"
KEEP_STORE=1 run "init-verdict-store runs twice and the store then works" 0

# Migration: a legacy multi-entry log imports verbatim, and re-importing it or its tail is harmless.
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
record <"$WORK/legacy-link.md" || fail "importing a legacy log through a symlink failed"
cmp -s "$WORK/legacy.md" <(stored) || fail "the legacy log was not imported verbatim"
KEEP_STORE=1 run "an imported legacy log admits its latest PASS" 0
KEEP_STORE=1 run "an imported legacy log keeps its other PRs' verdicts" 0 --pr 43
KEEP_STORE=1 run "an imported legacy log keeps its escalations" 1 --pr 44 --head "$other"
reports R2 R3 R4 R5 R6 R7 Never-auto Tier 'Worst credible failure' Detection 'Verification budget' 'Scope-growth trigger' Rollback Verdict
record <"$WORK/legacy.md" || fail "re-importing the legacy log failed"
KEEP_STORE=1 run "re-importing the same legacy log resolves to the same verdict" 0
sed -n '/^## example\/repo#43/,$p' "$WORK/legacy.md" | record || fail "importing a legacy tail failed"
KEEP_STORE=1 run "importing a tail of the legacy log resolves to the same verdict" 0
