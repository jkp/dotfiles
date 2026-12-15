# Gate procedure

Companion to [SKILL.md](SKILL.md). This file changes rarely.
The growing judgement lives in [rules.md](rules.md).

## 0. Trigger

Run this procedure automatically when a PR under Jamie's merge
authority reaches merge-ready (review approved, required checks
green, repository merge requirements met). The coordinator or its independent
gate evaluator runs it; Jamie does not request it per PR.
Run it before calling a merge tool or reporting a PR ready. Code review
has already finished pre-submit. This procedure decides merge authority
(`PASS` or `ESCALATE`).

## 1. Gather inputs

For the target PR, collect (read-only via GitHub / `gh`, without
modifying any worktree):

- Current head SHA, base SHA, and changed file list / diffstat.
- Required check status for that exact head.
- Current assessment from the applicable source in SKILL.md: verdict, findings,
  and the full Risk profile (Tier, Worst credible failure,
  Detection / recovery, Verification budget, Scope-growth trigger).
- The PR description and brief / linked task scope, so scope growth can be judged.
- Any linked PR stack position; judge one layer at a time.
- Which base the checks ran on, and whether the test suites ran or
  were restored from a cache. Green checks on an old base, or on
  results the author's machine produced, are weaker evidence: say so.
- What merged to the base since the branch was cut. A clean textual
  merge can still break on a renamed prop or a changed default.

While required checks are pending, the coordinator watches the PR and
rechecks the current head and its checks when the watch wakes it.
If review evidence is stale or findings are unresolved, the verdict is
ESCALATE with the missing input named.

In a local-evidence repository (see SKILL.md), `mise run gate-evidence --
<pr>` supplies the head, review verdict, check status and tier in one
call; read findings from the review ledger file it names.

When neither repository assessment mechanism exists, use the independent
assessment recorded in the shared verdict store as described in SKILL.md. Verify
the reviewer's independence, exact head, full profile and supporting evidence;
repository-required reviews and checks still apply.

## 2. Tier floor (from the Risk profile)

| Risk profile Tier | Gate floor |
| --- | --- |
| low | Eligible for PASS if all rules pass |
| medium | Eligible for PASS if all rules pass |
| high | ESCALATE for Jamie's approval |

Jamie's rules may raise a PR above its floor. They may never lower it.

## 3. Apply the rules

Evaluate every rule in rules.md against the PR metadata, file list,
PR description / Risk profile, and review report. For each rule record:
`PASS`, `FAIL`, or `n/a`, plus one line of evidence (PR text, file
list, or review report). "Pass" without evidence is a fail. Report
anything you could not verify, in so many words.

Open a specific diff hunk only when the file list or PR text leaves a
rule ambiguous (for example, a changed config file whose default is not
stated in the PR description). If the PR's evidence is too thin to
confirm PASS, ESCALATE — do not turn this gate into a second code
review to fill in the blanks.

Also check the Risk profile and PR claims against the evidence:

- Does the file list stay inside the Verification budget claimed?
- Has a Scope-growth trigger been hit without the profile changing?
- Is Detection / recovery still true for the files and changes described?
- Do promised artefacts and named callers exist, and is any finding the
  author marked "accepted" actually acceptable to merge without Jamie?

A stale or understated Risk profile is an ESCALATE with the gap named.

## 4. Verdicts

### PASS

All rules pass on the reviewed head, the tier allows PASS, checks are green,
and findings are resolved. Append a complete verdict entry (section 6).
Run `~/.agents/skills/jamie-merge-gate/check-verdict --repo <owner/name> --pr <n> --head <sha>`
yourself before merging. Apply the same preflight
after Jamie approves an escalation.

Merge immediately with T3 `pull_request_merge` while the required checks
are green on the reviewed head. Pass `repository`, `number`, the reviewed
`expectedHeadSha`, and `auto: false`. Use a method the repository allows,
preferring squash when allowed. Check with
`gh repo view <owner/name> --json squashMergeAllowed,rebaseMergeAllowed,mergeCommitAllowed`.
Never pass `stack: true` or arm auto-merge. Re-run the gate if the head changes.
Coord checks the entry before the merge call and writes the initiative
checkpoint when the T3 merge call confirms the merge.
A coord denial is final for that entry. Correct the record and rerun the
check before retrying through T3. Never work around the denial with `gh`.
Report the PR, head SHA, tier, and any sampling selection.

### ESCALATE

Tier high, a never-auto class (see rules.md), any failed rule, missing
or stale evidence, or a genuine trade-off. Produce one merge packet and
park it:

- PR link and exact head SHA
- Risk profile Tier and Worst credible failure
- Gate result per failed/flagged rule, with evidence
- The single decision Jamie needs to make, in one sentence
- Rollback / revert path

Also record an exact-head entry ending in `- Verdict: **ESCALATE**`
(section 6), so it supersedes any earlier PASS for that head and the
checker refuses the merge. Save the packet once, as its own item in the
run's durable store, and park only this PR; other work carries on. It reaches Jamie with
the run's other saved questions once the run is out of road, through
the host's question tool when it has one. Do not repeat the ask in
goal continuations, scheduled wakes, or later turns.

### APPROVED BY JAMIE

When Jamie approves the escalated PR at its exact head, write a complete
entry with the approval evidence. The recorded decision authorises the
merge despite high tier, failed rules, or a never-auto hit. Keep each
rule answer with its evidence, the never-auto status and evidence, and
the full Risk profile. Run the same `check-verdict` preflight and merge
directly at that head once required checks are green and any repository
requirements have been met.

## 5. Learning capture

When Jamie corrects a PR, catches an escape in a spot check, or finds
a problem after merge:

1. Route the miss first:
   - **Code-review miss** (bug, behavioral regression, unnecessary
     coupling, over-broad check/task inputs, weak test): fix in
     `review-workflow`, repo `AGENTS.md`, or a deterministic check.
     Record the escape in the sampling log (step 4), and stop — do
     **not** add a code-review rule to `rules.md`.
   - **Merge-authority miss** (a reviewed, green PR should have
     escalated to Jamie): continue to steps 2–4.
2. Classify the miss: no rule existed / rule existed but its answer
   was wrong / gate looked at the wrong scope / Risk profile wrong.
3. Draft the rules.md change in the capture format at the end of
   rules.md, describing Jamie's example without naming the repository
   or PR (rules.md is published). Show Jamie the draft; append only
   after his approval.
4. Record the escape, with the PR link, in the repository's sampling
   log (section 6), whether or not a new rule results.

Fixing the single PR without drafting the rule (or fixing the upstream
review check) is a half-finished job.

## 6. Sampling (spot checks)

Purpose: audit the gate's honesty, not re-review every PR.

- Among PASS verdicts, select every 5th PR for post-merge audit
  until 20 consecutive PASS audits are clean; then every 10th;
  then every 15th. Any escape resets the count to 0 (back to 1 in 5).
- Always sample (in addition to the count) when a PASS is unusually
  large or introduces many new files.
- Also sample a PASS that touches the class of a rule learned from an
  escape (a spot check or post-merge miss, not a seeded rule) in the
  last 14 days, at most one such PR per rule per week. Broader
  clauses swamped Jamie's queue and the audits stopped.
- Sampled PRs merge normally. The audit task surfaces afterwards:
  Jamie gets the PR, the gate's per-rule answers, and the Risk
  profile. He checks the answers; he opens the diff only where an
  answer looks wrong.
- An audit that finds nothing still gets one line in the sampling
  log. An audit that finds something triggers section 5.

Each repository has its own sampling log, so counters and escapes never
cross repositories. Find it from the repository's main checkout
(first entry of `git worktree list --porcelain`):

1. `<checkout-name>-beads/merge-gate-log.md` beside the main checkout,
   when that private tracker workspace exists.
2. Otherwise `${XDG_STATE_HOME:-$HOME/.local/state}/jamie-merge-gate/<owner>-<repo>.md`.

Create the log on first use with the counter lines (PASS verdicts since
last sample, PASS audits since last escape, current sampling rate, last
escape) and the audit table. Never keep sampling state in the skill
directory: it is published and shared across machines.

### Verdict entry

Record each entry in the shared verdict store, a table in coord's Dolt
database, by piping it to
`~/.agents/skills/jamie-merge-gate/record-verdict --repo <owner/name>`.
Every host then sees the same entries. Sampling counters stay in the
sampling log. Entries are append-only: to correct a verdict, record a new
complete entry, which supersedes the old one. Each recorded entry is
judged on its own, newest first; the first that has a section for the PR
and head decides, so make every entry complete. `check-verdict` reads the
store and fails closed (exit 2, merge refused) when it cannot reach it, so
retry once the store is back; never work around it. Start with a
heading naming one PR, such as `## owner/name#n`, and add
`- Head: <40-hex SHA>` using the full reviewed head. Older entries can
instead identify the head as `(head <40-hex SHA>, …)` in the heading.
Within an entry, a section ends at the next heading, including a nested
heading, and the latest section for the same PR and head wins.
Repeat the full entry when re-gating.

- Give `Tier:` (low, medium, or high), `Worst credible failure:`,
  `Detection:` (or `Detection / recovery:`), `Verification budget:`,
  `Scope-growth trigger:`, and `Rollback:` each a value.
- Give each live rule its own answer, such as `- R2: PASS — existing configs remain valid`
  or `R2 PASS (existing configs remain valid)`. Include at least 12 non-space
  characters of evidence per rule, including for `n/a`.
- Record `Never-auto: clear` or `Never-auto: hit` followed by evidence about
  the applicable classes.
- Write exactly one verdict line, `- Verdict: **PASS**` or
  `- Verdict: **APPROVED BY JAMIE**`. Trailing whitespace is allowed.
  Put any explanation on a separate, optional `- Reason:` line. The
  checker ignores that line when deciding merge authority.
- For Jamie's approval, add
  `- Approval: Jamie approved merging <full 40-hex head SHA> on <YYYY-MM-DD> in <thread or message reference>`.
  Use the same full SHA as `--head`.

### Store setup and migration

`init-verdict-store` creates the table and its triggers that refuse
updates and deletes. It is idempotent; run it once per deployment (step 2
below). All three tools find the database through
`~/.config/jamie-merge-gate/beads-dir` (under `$XDG_CONFIG_HOME` when set),
which chezmoi renders on coord hosts from the same data as coord's
`[registry] beads_dir`. It holds one absolute or `~/` path to a workspace
that itself contains `.beads/metadata.json`, and each invocation reads it
once and binds bd to exactly that workspace. Without
the file, `check-verdict` denies every merge and `record-verdict` writes
nothing.

To import a legacy per-host log, run
`record-verdict --repo <owner/name> --legacy < <legacy log>`, naming the
repository explicitly because file names can't be split reliably. The
whole file becomes one legacy entry, so its latest section for each PR and
head still wins within it. The stored text is the file's text, plus one
trailing newline if it lacked one. Legacy imports never override a verdict
recorded through `record-verdict`; among legacy imports, the later import
wins. Always import whole files, never a tail: a tail is parsed on its
own, so a fence it closes would open instead. Replaying an unchanged file
writes nothing.

Cut over in this order. The pause is enforced: no host has the tracker
file from deploy until reconciliation is done, so every coordinated merge
is denied and no agent can record a live verdict meanwhile. Keep the pause
to minutes. Every store command during the pause (init, imports, fresh
verdicts) runs with a temporary `XDG_CONFIG_HOME` whose
`jamie-merge-gate/beads-dir` names the workspace.

1. Merge the change.
2. On the operator's host, run `init-verdict-store` with the temporary
   `XDG_CONFIG_HOME`.
3. Deploy the skill and coord's config to every host back-to-back, without
   `~/.config/jamie-merge-gate/beads-dir` (apply those targets only; a full
   `chezmoi apply` would create the file and end the pause early). From
   here every coordinated merge is denied: the pause has begun.
4. On each host, for each legacy file, oldest first: rename it to
   `<name>.migrated` (atomic on the same filesystem), then import the
   renamed file whole with `--legacy`. A stale writer's later append then
   creates a new file at the old path instead of being lost. If the
   legacy path is a symlink, rename the link itself and import from its
   target.
5. Reconcile. Compare each repository's imported files section by section
   for each exact PR and head. For every PR and head whose verdicts differ
   across files, record a fresh live verdict with `record-verdict` (without
   `--legacy`): the right verdict when you can resolve the conflict, and
   otherwise an entry ending in `- Verdict: **ESCALATE**` for that exact
   head, so the denial persists after activation. Do this even when you
   know which file is newer: one import outranks another as a whole file,
   so a later file can restore a stale PASS for a PR it holds an older
   entry for.
6. Sweep. On every host, any new file at an old legacy path is renamed and
   imported whole exactly as in step 4, and its PRs and heads go through
   step 5. Repeat until a sweep finds no new file anywhere.
7. Immediately after a clean sweep, apply
   `~/.config/jamie-merge-gate/beads-dir` on every host. This ends the
   pause.
8. Start a fresh file at each old legacy path that carries the sampling
   counters forward (the fallback sampling-log path is the same file).
   Then verify with `check-verdict` for a recent PR and head on each host.

Residual risk: after step 7, an agent still following the old
instructions may append to a legacy file nobody reads again. Its merges
are denied, but its escalation is invisible to the shared store, so
re-gate any PR escalated during the cutover window.
