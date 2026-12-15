---
name: jamie-merge-gate
description: Jamie's personal merge gate, invoked by a coordinating or reviewing agent when a PR under Jamie's merge authority is ready to merge at its reviewed head.
---

# Jamie Merge Gate

Jamie does not invoke this gate per PR. If he has to ask, the setup has
failed. Coordinators and gate evaluators invoke it automatically.

Load this skill when any of these is true:

- You are setting up or acting as a coordinating thread that holds merge
  authority for its delegates' PRs. Load it at setup, before delegating,
  so the charter below governs every PR the coordinator produces.
- A PR created under Jamie's merge authority reaches merge-ready:
  review approved, required checks green, repository merge requirements met. Load it
  before calling any merge tool and before
  reporting the PR as "left unmerged for Jamie's review".
- You are the independent gate evaluator for such a PR.
- Jamie catches something in a PR that existing review missed. Load it
  then for the learning-capture step only (see Self-improvement).

Jamie invokes it directly only in two cases: designing or amending the
merge charter for an initiative, and approving a drafted rule change.

This is Jamie's personal gate. It is not team policy, must not be copied
into a tracked team repository, and must not change team review
requirements.

This gate is strictly a **merge-authority decision** — can an agent safely
merge this reviewed, green PR without Jamie? It is **not** a second code
review. Bug hunting, regression checks, coupling, and check/policy scoping
happen pre-submit in the repository's code review workflow, not post-CI here.

## Coordinator setup

Any coordinator thread Jamie starts holds merge authority under this
skill by default, unless Jamie explicitly says it does not. This
charter governs every PR the coordinator produces:

> Merge authority: you hold it for PRs this coordinator creates.
> Apply the jamie-merge-gate skill to every such PR when it reaches
> merge-ready. On PASS, merge immediately at the reviewed head.
> While required checks are pending, watch the PR and resume when they finish.
> ESCALATE saves one merge packet and parks. High-tier PRs require my
> recorded approval. I process escalations in batches.

A coordinator set up this way must, for each delegate PR:

1. Track the PR from creation (linked to the delegate thread).
2. At merge-ready, act as or spawn an independent gate evaluator
   (never the implementing agent) and run this gate.
3. Act on the verdict itself. "Merge-ready, left for your review"
   is a charter violation for PASS-tier work, not a handoff.

## Starting point: the PR's own Risk profile

Use the repository's review-workflow report when one is provided. Read the
latest one for the PR's current head before applying the gate. It contains:

- `Risk profile` Tier: low, medium, or high
- Worst credible failure
- Detection / recovery
- Verification budget
- Scope-growth trigger
- Verdict (approve / findings) and the exact reviewed head SHA

Get it from the PR's review comments (the `github-actions[bot]`
claude-review-summary / review-workflow report), not from the PR body.
If that workflow exists but its assessment is missing, stale or failing,
do not substitute another assessment: obtain the required current evidence
or ESCALATE with reason "no current risk assessment".

**Locally-posted review-workflow reports.** In a repository without a CI
review workflow, `review-workflow local post` publishes the same
`<!-- claude-review-summary -->` comment (with
`<!-- review-workflow-report-source: local -->`,
`<!-- review-workflow-local-head: <sha> -->`, and
`<!-- review-workflow-local-verdict: ... -->`) under the local `gh` user
rather than `github-actions[bot]`. Because that login is shared with the
implementing agent, do not trust the comment on authorship alone: accept it
for the PR's exact current head only when backed by independent verification
— either through the repository's `mise run gate-evidence -- <pr>` task
(verifying the `review-workflow` packet/ledger) or because the independent
gate evaluator ran `review-workflow` itself. Never accept a hand-authored
comment from the implementing agent.

**Local-evidence repos.** A repository that defines a `gate-evidence` mise
task reviews and verifies locally instead of on GitHub. There, run
`mise run gate-evidence -- <pr>` from a checkout of that repository: it
checks the PR's exact current head for an approving local review, a
clean-checkout build + test pass, and the Risk profile tier from the
`review-workflow` report or PR body (the rest of the profile is there too).
Its output replaces the review comment and the required checks above; any
MISSING or INVALID line is a missing input. Such a repository may have no
branch protection. On PASS, use the same preflight and direct T3 merge
call below.

**Repositories without either assessment mechanism.** First verify that the
repository has neither a review-workflow Risk profile nor a `gate-evidence`
task. An independent reviewer (never the implementing agent) may then produce
the full Risk profile above and a review verdict against the exact current
head. Record the reviewer identity, head SHA, evidence, limitations and all
profile fields durably in the verdict entry (see
[Verdict entry](GATE.md#verdict-entry)), and reference that record from the gate result. The same independent
reviewer may assess risk and apply the gate. An author's assessment, green CI
alone or a bare "no findings" verdict is insufficient.

This fallback changes only the source of the assessment. It must not bypass
repository-required reviews or checks, lower an existing tier, waive findings,
or relax the never-auto classes. A changed head needs a current assessment.
If the reviewer cannot establish the required evidence, ESCALATE.

This gate consumes that assessment. It may upgrade risk, add rules, or
require escalation. It must never downgrade a tier, waive a finding, or
override a repo requirement.

## Flow

Follow [GATE.md](GATE.md) for the full procedure. In short:

1. Confirm exact head, green required checks, review verdict, and Risk
   profile. While checks are pending, watch the PR and resume when they finish.
2. Apply every rule in [rules.md](rules.md) against the PR metadata, file
   list, PR description / Risk profile, and review report.
3. Return exactly one verdict. Record the [verdict entry](GATE.md#verdict-entry)
   with `record-verdict --repo <owner/name>` (entry on stdin); entries are
   append-only, so correct one by recording a new entry. Write the verdict
   line exactly as shown below, allowing trailing whitespace.
   An optional `- Reason:` line records the explanation and has no effect on
   the checker's decision.
   - PASS: record `- Verdict: **PASS**`, run
     `check-verdict` yourself, and merge immediately at the reviewed head.
   - ESCALATE: save one merge packet and park it for Jamie. Never re-ask
     in later turns. When Jamie approves the exact head, record
     `- Verdict: **APPROVED BY JAMIE**` and the affirmative `- Approval:`
     line with the same full 40-hex SHA as `--head`. That approval
     authorises an exact-head merge for high-tier changes, failed rules,
     and never-auto hits.
4. If the PR is a sampled spot check, audit the gate's own answers
   (see Sampling in GATE.md) instead of re-reviewing the whole diff.

The gate evaluator must not be the agent that implemented the change. If
you implemented it, delegate the gate evaluation.

Run `~/.agents/skills/jamie-merge-gate/check-verdict --repo <owner/name> --pr <n> --head <sha>`
against the complete entry before an approved escalation too. Merge
only through T3 `pull_request_merge`, with `repository`, `number`,
the reviewed `expectedHeadSha`, a repository-allowed method (prefer squash
when allowed), and `auto: false`. Check the methods with
`gh repo view <owner/name> --json squashMergeAllowed,rebaseMergeAllowed,mergeCommitAllowed`.
Never pass `stack: true`. Re-run the gate if the head changes.
A coord denial is final for that entry. Fix the record and rerun the check.
Never route around it via `gh`.

## Self-improvement

When Jamie catches something this gate missed — in an escalated PR, a
spot check, or after merge — first route the miss:

- **Code-review miss** (bug, behavioral regression, unnecessary coupling,
  over-broad check/task inputs, weak test): fix it in `review-workflow`,
  repo `AGENTS.md`, or a deterministic check — do **not** add a
  code-review rule here.
- **Merge-authority miss** (a reviewed, green PR that should have escalated
  to Jamie): draft the rule change using the capture format at the end of
  [rules.md](rules.md) — new rule or tightened wording, Jamie's example,
  and why the gate missed it — and append to rules.md only on Jamie's
  approval.

## Hard boundaries

- Never arm auto-merge under this gate.
- Escalate high-tier PRs, failed rules, and never-auto hits for Jamie's
  recorded approval. Repository requirements still apply after approval.
- Never merge to satisfy a schedule, a goal continuation, or a request
  to "keep going". Missing approval is a parked state, not a prompt
  to ask again.
- Do not post this gate's verdict to GitHub as team review, and do not
  present it as team approval. It is Jamie's personal automation.
