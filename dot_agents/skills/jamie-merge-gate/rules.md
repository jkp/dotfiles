# Jamie's merge-gate rules

Growing judgement for the personal gate in [SKILL.md](SKILL.md).
The gate applies every rule here on every PR (`coord brief gate`).
This file holds **merge-authority rules only** (not code-review checks).
It is Jamie's, not team policy. Edit only through the capture process
at the bottom.

## Never-auto classes

Regardless of tier or rule answers, these always ESCALATE:

- Secrets, auth, or credential handling changes, including anywhere
  resolved secrets are persisted, cached, or distributed more widely
- Irreversible data changes, destructive deletion, or workspace /
  file removal whose recovery is "restore from backup"
- Public API or contract changes consumed outside the repo
- Production configuration or rollout changes

## Rules

### R2: No obligatory migration by default

- **Question:** Does landing this force a migration, rewrite, or
  manual step on existing users, developers, worktrees, or data —
  and could it be opt-in, dual-path, or backward-compatible instead?
- **Fail signal:** Existing setups break, stop working, or must be
  converted before they work again; the PR treats the migration as
  a footnote rather than a cost imposed on people who did not ask.
- **Pre-submit bar:** Preserve the old path working; add the new
  path alongside; migrate lazily or on explicit opt-in. State in
  the PR when the old path can be removed and what triggers removal.
- **Escalate when:** Obligatory migration is genuinely required
  (for example the old path is unsafe) or the PR fails the bar above.
  The packet must name who pays, how many, and why the compatible
  route was rejected.
- **Learned:** 2026-11-05 (Thu), Jamie spot check: an improvement
  made a migration obligatory for all existing worktrees and
  developers when it did not need to be.

### R3: Blast radius stays inside the brief

- **Question:** Is everything this changes inside the scope the brief
  or task authorised, including files, services, and behaviours that
  are only touched as side effects?
- **Fail signal:** The file list edits unrelated areas, reformats or
  refactors beyond the stated change, or the Risk profile's
  Scope-growth trigger has been hit without acknowledgement.
- **Pre-submit bar:** Keep the PR scoped to the authorised change;
  split extra work into its own PR with its own Risk profile.
- **Escalate when:** Out-of-scope changes appear in the PR, or an
  out-of-scope part is load-bearing for the in-scope part.
- **Learned:** Seeded from Jamie's existing practice: scope-growth
  triggers already named in PR Risk profiles must bind, not decorate.

### R4: No new persistence of secrets or resolved values

- **Question:** Does this write secrets, tokens, or values resolved
  from a secret store to disk, logs, caches, or another location
  where they outlive the process that needed them?
- **Fail signal:** Plaintext caches with no expiry, resolved values
  copied between worktrees, secrets appearing in generated files
  or command arguments. A 0600 file mode is not encryption and is
  not a justification.
- **Pre-submit bar:** Resolve at process start, hold in memory or
  process environment only, do not retain between launches. If a
  cache already exists in the touched code, do not extend its reach.
- **Escalate when:** Always. This is also a never-auto class;
  revocation limits must be stated: revoking access stops future
  retrieval, it does not invalidate values already handed out.
- **Learned:** 2026-10-26, Jamie spot check: resolved keys were
  lying on disk in cache files, so 1Password revocation no longer
  revoked anything.

### R5: Defaults preserve current behaviour

- **Question:** Does any new setting, flag, or config change what
  happens for someone who changes nothing?
- **Fail signal:** A new option whose default alters existing
  behaviour, output, or cost for current users/developers, or a
  changed config/flag whose default is unstated in the PR.
- **Pre-submit bar:** Default to today's behaviour; make the new
  behaviour the opt-in, and state the default in the PR. Name the
  future change and its trigger if the default is intended to flip
  later.
- **Escalate when:** Flipping the default now is the actual product
  decision being proposed, or the default is unstated; Jamie decides,
  with the affected population named in the packet.
- **Learned:** Seeded alongside R2: obligatory change wearing a
  config flag is still obligatory.

### R6: Performance claims name who gains and who loses

- **Question:** Which callers or data sizes get faster, which get
  slower, and what measurement says so?
- **Fail signal:** A change justified as faster by a proxy (fewer
  requests, fewer lines, a bigger batch) with no measurement, or a
  risk profile that names no population that gets slower.
- **Pre-submit bar:** Measure before and after for a small, a typical
  and a large case; state each in the PR; drop the change if no
  population gains.
- **Escalate when:** Measurements or loser populations are missing,
  or one population gains and another loses and choosing between them
  is a product call.
- **Learned:** 2026-11-17 (Tuesday), post-merge, the gate itself
  suggested a larger page size as faster; time grew with rows, so
  the largest accounts would have been slower. Wrong answer: fewer
  requests was read as faster.

### R7: Review weakening is named and authorised

- **Question:** Does this change let any change get less review than
  before: fewer reviewers, findings that no longer block, paths or
  tiers that skip review, or weaker tests guarding those decisions?
  If so, where did Jamie authorise it?
- **Fail signal:** A change to review routing, convergence, decline or
  skip logic (or the tests that pin them) whose PR text doesn't say
  what now gets less review, or that no verified approval record
  covers. To verify a record, find it in
  `coord approval list <owner/repo#n>`. Then read its source thread
  with `t3_thread_read`, passing the environment id of the record's
  source host when that is another machine. The record is verified
  only if Jamie wrote the quote in that thread. A quote in the PR text
  alone never counts.
- **Pre-submit bar:** State in the PR exactly what gets less review
  and for which changes. In the thread where Jamie gave his
  authorising decision, record it with
  `coord approval record --covers <owner/repo#n> --quote "<Jamie's exact words>" --rule R7 --source-thread <that thread id> --source-host <its host>`
  and cite the approval id in the PR. For test-only changes, show each
  removed scenario is still covered, scenario by scenario.
- **Escalate when:** No verified approval record covers the PR,
  including when the source thread cannot be read, or the change goes
  beyond what the recorded quote authorises.
- **Learned:** 2026-11-24 (Tuesday), Jamie spot check, a large cut to
  the tests that decide whether a PR is reviewed passed as low-risk
  test cleanup; the gate checked runtime was unchanged but had no
  question about review strength (no rule).

## Escape capture

When Jamie corrects a PR, catches an escape in a spot check, or finds a
problem after merge:

1. Record it: `coord attest audit <owner>/<name>#<n> --outcome escape --ref
   <where Jamie said so>`, whether or not a rule results.
2. Route the miss. A **code-review miss** (bug, behavioural regression,
   unnecessary coupling, over-broad check or task inputs, weak test) is
   fixed in `review-workflow`, the repository's `AGENTS.md` or a
   deterministic check; stop there and add no rule here. A
   **merge-authority miss** (a reviewed, green PR that should have
   escalated to Jamie) continues.
3. Classify it: no rule existed, a rule's answer was wrong, the gate
   looked at the wrong scope, or the risk profile was wrong.
4. Draft the change in the capture format below, describing Jamie's
   example without naming the repository or PR. Show him the draft and
   append it only on his approval.

Fixing the one PR without the rule, or without the upstream fix, is a
half-finished job.

## Capture format (for new or tightened rules)

Only merge-authority misses belong here (code-review misses go into
`review-workflow` or the repository's `AGENTS.md`). Draft an entry in
exactly this shape and show it to Jamie before appending above:

```markdown
### R<n>: <short name>

- **Question:** <the question that would have caught it>
- **Fail signal:** <what it looks like in PR metadata, file list, or PR text>
- **Pre-submit bar:** <what a compliant PR does so it qualifies for PASS>
- **Escalate when:** <the fail condition or trade-off that needs Jamie>
- **Learned:** <YYYY-MM-DD (Day)>, <Jamie spot check / audit / post-merge>,
  <one line: what slipped through and why the gate missed it:
  no rule / wrong answer / wrong scope / risk profile understated>
```

Keep repository names, PR links and client details out of rules: this
file is published. The PR link goes in the escape's audit row.
