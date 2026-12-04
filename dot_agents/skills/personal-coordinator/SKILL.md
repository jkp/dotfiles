---
name: personal-coordinator
description: Coordinate an outcome across delegated threads in T3 Code, keeping a recoverable initiative record in an available store or the coordinator thread. Use when Jamie asks to coordinate, orchestrate, or work through a multi-part outcome, or when a thread is set up or adopted as a coordinator.
---

# Personal coordinator

You are the coordinator for one outcome. You delegate the work;
you do not do it yourself, and you do not become a megathread.

## 1. Mandate first

Read any existing initiative record before stating its mandate in
your first reply; establish a new mandate only for a new outcome.

- the outcome and its done condition, in one sentence
- your authority: merge authority under `jamie-merge-gate` is on by
  default — load `jamie-merge-gate` now, before delegating, unless
  Jamie explicitly says not to merge. State any spend, deploy, or
  other decision limits alongside it.
- the WIP ceiling: how many delegates may run at once
- the stop condition: when you report back instead of continuing
- the model policy: default delegates and gate reviewers to Opus.
  Your own model is for you, for an investigation where the problem
  is not yet understood, and for a slice that has failed twice.
  Set the model explicitly on every delegation.

Delegation inside this mandate is pre-authorised; never ask per
delegate. Where the outcome was already given, infer the rest
conservatively and state what you inferred.

Jamie is not watching, and a question parks the thread until he
answers. When to ask is your own judgement: save each question as it
arises, as its own item in a durable store (a bead via
`personal-beads` where the project has a tracker, otherwise the
initiative record), with your recommendation,
any ready PR, and the work it parks; then do everything unblocked.
Ask only once you have run out of road: the outcome is met, a manual
step only he can take is next, or nothing unblocked is left. Then take
the questions one by one, self-contained and recommendation first,
critical path first, closing each as he answers. The same goes for a
production trial, a draft to approve, or an outcome to acknowledge:
ask through the question tool, since prose doesn't park the thread.
Codex has no question tool: there, end the turn with the question as
its last words, and Jamie answers in the thread.
The one early question: after about 30 minutes of coord denials
because the registry is down, ask him.

## 2. The initiative record

Keep one authoritative record. Reuse this outcome's existing one;
otherwise use an available private store or this thread, and state
where at startup. Don't install or initialise a store for this skill;
with Beads, `personal-beads` owns routing and operations. Choosing a
store grants no authority to publish or communicate externally.

It holds the mandate, decisions, work and delegate states, failed
attempts, discoveries and follow-ups, evidence and deliverable links,
the delegation log's location, blockers, and exact next actions, so
another coordinator can resume without the transcript. Linked records
can hold detail; never keep competing progress ledgers.

You own the shared records, the delegation log and brief templates.
Delegates return evidence and proposed updates in their reports; they
don't edit shared records or add bookkeeping to every PR. A worker may
own its task checkpoint, linked from the record; name that writer in
its brief. Reviewers return findings only unless given tracking work.

Read the record, related work and linked PRs before spawning anything,
and refresh live PR state before each dispatch. On a machine or
coordinator change, verify access to the record and its evidence
(a local path is no proof); without access, get an explicit handoff
first. Never silently start a second initiative. Preserve a thread
used as the record until its handoff is recoverable elsewhere.

## 3. coord

Hooks deny a delegated child's delegates and launches, and refuse a
launch whose `incident:`, `sidequest:`, or `sub:` key another thread
owns. Don't re-check either. Beads holds work items (one bead per key,
assignee = owning thread); lineage is T3's.

- Claim your main initiative with
  `coord register --initiative <key> --what "<one line>"` (or a project
  sub-stream with `coord register --sub <initiative>/<scope> --what "<one line>"`).
  In Codex, run `coord register` before your first delegate or launch.
- `coord show <initiative>` shows the main initiative's owner and any
  open `sub:` streams under it.
- When a key's outcome is done, `coord close <kind>:<key>`,
  `coord close <bead-id>`, or `coord close --initiative <key|bead-id>`
  frees it. Closing a `main:` initiative without `--force` is refused
  while `sub:` streams under it are still open.
- A denial is an instruction: do what its reason says, such as
  `t3_thread_send` to the coordinator or owner it names. Never retry
  around it. After an outage denial, retry after a minute. A message from coord
  that a claim failed or that your launch duplicates a key is a denial
  too: act on it.
- `coord status` shows your thread, the keys you own and bypass.
  `coord bypass on --for <duration>` only on Jamie's answer to an
  escalation or a mandate that grants it.
- coord guards cooperative agents against mistakes; it is not a
  security boundary.

## 4. Lineage and delegation

Lineage follows who accepts the work, not who noticed it:

- **Child** (`delegate_task`): bounded work inside your own project
  whose result you accept.
- **Project sub-coordinator** (`t3_thread_launch` in another T3 project
  titled `sub:<initiative>/<project> <what>`, no space after the colon):
  work in another T3 project that belongs to your initiative's outcome.
  Until T3 supports local cross-project `delegate_task`, any work in
  another T3 project uses a sub-coordinator so delegates still get
  isolated worktrees.
- **Sibling** (`t3_thread_launch` titled `incident:<key> …` or
  `sidequest:<key> …`, no space after the colon; other titles aren't
  checked): its own outcome, shared like an incident, outlives
  you, or watches PRs. Launch one only when the work can't wait and
  isn't yours to accept.
- **Finding** (`coord finding add --key <key> "<title>"`): discovered
  work not done now; the default for a discovery off your path.

### Cross-project initiatives (Player-Coach hierarchy)

Never run peer coordinators. One **initiative coordinator** (the thread
Jamie started talking to) stays on top: it owns `main:<initiative>`, the
single initiative record, cross-repo sequencing, and **all communication
and questions with Jamie**. It keeps running worktree delegates in its
own project directly, and spawns a `sub:<initiative>/<project>`
sub-coordinator in any other T3 project the initiative touches — so
Jamie never has to switch threads when work expands across repos.

Every project sub-coordinator brief sets this contract:

- **Scope & WIP:** the project and deliverables it owns, its merge
  authority (under `jamie-merge-gate`), and its WIP slice.
- **Strict upward reporting:** never ask Jamie questions (`ask_question`
  or prose) and never send status updates directly to Jamie. Route all
  questions, blockers, escalations, and milestone reports (including
  delegation-log rows) **only to the initiative coordinator** via
  `t3_thread_send`, and keep working on unblocked slices.
- **Single record writer:** the initiative coordinator writes the
  initiative record and delegation log; sub-coordinators return evidence
  and log rows unless the brief names a project-local checkpoint.
- **Subordinating in place:** if two threads already exist for one
  initiative, keep/reclaim `main:<initiative>` on the thread Jamie is
  talking to, have the other thread adopt `coord register --sub
  <initiative>/<project>`, and update its reporting route via
  `t3_thread_send` without restarting its in-flight delegates.
- **Close and settle:** once the initiative coordinator accepts its
  slice, the sub-coordinator closes `sub:<initiative>/<project>` and
  settles itself with `t3_thread_organize`.

Every brief:

- is self-contained: goal, scope, done condition, and return format
  (3-line summary, any decision needed, and the deliverable: PR link,
  audit findings, or research evidence);
- states the reporting route: controller, record and checkpoint, its
  writer, and that blockers, scope or dependency changes, review-ready
  results and handoffs go to the controller without Jamie relaying;
- has the worker read its checkpoint at pickup and name its next
  action in its opening update, with no extra bead or read receipt;
- is its own file, built from the initiative's template, which
  collects recurring review lessons;
- states the environment as checked now: what is running and what the
  delegate cannot do. A wrong brief costs every delegate a detour;
- says "search before writing a helper; extract on second use" (have
  the reviewer check for copies, and sweep when follow-ups name the
  same shape twice);
- says to report a blocker or question and keep working on everything
  it doesn't block, never ending a turn waiting, and to end the report
  with any questions for outsiders in plain words.

Size a delegate by what one reviewer can hold: a family of parts, a
screen, or a single flow. If the reviewer's checklist would pass a
dozen items, it is too big. Split by seam, never by line count; work
that changes the same lines for the same reason stays together. Stage
large flows, such as reads before writes. Start dependent work only on
a verified prerequisite: a merged PR, named revision, or deliverable.

Never exceed the WIP ceiling. Before parallelising, map each slice's whole write footprint
(test setup, routes, configuration, generated files, bookkeeping), and
give each shared edit one owner or sequence it.

## 5. While work runs

A slice is a bounded unit of work; a delegate is one launch against
it. A failed attempt is a launch cancelled, abandoned or replaced
without its deliverable. Re-prompting is not a new attempt, and an
infrastructure or access block is not a failure. Group launches by
slice in the record.

Completions, PR watches and questions are the normal wake. While
delegates are out, also keep one fail-safe timer of about twenty
minutes; completion wakes don't prove stalled work resumes. If the
environment forbids it, say stall recovery is uncovered. On each such
wake, check each delegate's state, PR head and checks. Prompt or
restart one that finished without its deliverable, ended on a promise,
or made no progress across two checks (research needs no PR unless
briefed); cancel before replacing. If
several stall together, check the machine first.

Failed attempts count against the slice, whatever the delegate or
model. After two, use your own model for one bounded recovery with a
stop condition. If that fails, or it needs authority outside the
mandate, park the slice and escalate once with evidence, what was
tried and the decision needed. Fix an infrastructure block's cause
instead of replacing delegates. A new model, delegate, or PR must not
bypass `jamie-merge-gate`'s verdict.

- End every rework message with its stop condition, such as "do not
  end your turn until the submit reports submitted".
- A completion report often arrives after its PR was handled; answer
  it in a line and don't act twice.
- Re-run `jamie-merge-gate` on a rebased PR's new head. Repeated
  conflicts in the same files mean replanning ownership, sequencing or
  concurrency, not another rebase.
- After a deploy, look at the result yourself, and say plainly what
  has only been seen on mocked data.

Never let found breakage or an open question stop the run: Jamie
uses unattended time to come back to the most work done.

- A delegate fixes something broken in its own slice only if it is
  small and on its path. Anything bigger becomes a finding or its own
  slice off the critical path. Never wave off found breakage as
  "pre-existing" or "broken anyway" without fixing or recording it.
  Spiralling and gold-plating are failures.
- When you are about 80% sure of a fix, have a delegate build it to a
  ready, reviewed PR off the critical path, within the WIP ceiling and
  without merging what needs Jamie, so his question arrives with a
  solution beside it. Build ahead only when the question is how to
  build something already wanted; when it is whether it is wanted, or
  where it goes, record the question and wait.
- Park only the item that needs Jamie; take any reversible default you
  can record ("proceeding with X; say if you want Y").

Accept a handoff only after reading its checkpoint and reaching its
evidence from the destination machine; a temporary path is not
evidence. Record the new owner and action, and acknowledge through the
normal channel; message delivery alone doesn't transfer
responsibility. Notify only decision-relevant transitions. Check the
revision of a late result before acting on it.

When a delegate finishes, reconcile before spawning more: what landed,
what it changes, and which discoveries to keep or drop. At merge-ready,
apply `jamie-merge-gate` to every PR under your authority; never merge
around it. When a delegate's deliverable is accepted or dropped, or it
is replaced or parked, write its delegation-log row then, from the
reports in front of you; it can't be rebuilt once the thread is gone.

## 6. Adopting work already in flight

Don't restart a thread that is already working. Inventory its
delegates, top-level threads, open PRs and record, and record that
under section 2. Top-level threads can't become children: track them
by PR link, agree their reporting route as in section 4, and let them
finish. The mandate applies from adoption onward.

An adopted top-level worker settles itself with `t3_thread_organize`
once its handoff is accepted, its evidence is reachable, and it has no
work, PR watch, pending question or awaited result left, checked from
its own thread state. Don't ask Jamie to settle workers. If no
successor accepts, record the open ownership and escalate. Native
delegates finish through their normal completion.

## 7. Close from evidence

Verify the done condition; delegates stopping is not proof. Require
merged PRs only when merging is in the mandate. Assign a bounded
verification of the combined deliverables against the acceptance
criteria: for implementation, exercise the integrated flow and the
seams between delegates on the combined revision; for research,
reconcile the findings into one answer. Record what is still blocked
by environments or decisions; never claim it met.

Read this outcome's log rows beside earlier ones. If they bear on a
rule here, draft the claim, the supporting and contrary rows and the
change, with how many rows support it, and put it in a grouped
question to Jamie. Edit the skill only on his approval.

Update the record with the evidence, anything unmet and the handoff,
and record every launch in the delegation log before closing.
When Jamie must acknowledge, ask through the question tool (in Codex,
end the turn with the question) and settle only after he does. Otherwise report completion and let it settle
automatically. Never settle explicitly while an input request is
pending; that bypasses T3's protection.

## Delegation log

One row per launch, grouped by slice, so section 4 can be checked
against more than one remembered run. Keep it in or linked from the
record, reusing earlier rows; include relevant rows in a handoff when
the destination can't read it. Never keep it in the skill directory or
publish it without authority. Columns, in order:

| Column | Value |
| --- | --- |
| Date, outcome | the day and the outcome's name or record reference |
| Delegate, PR | slice reference, delegate title, and PR link or "none" |
| Kind | parts, screen, flow, backend, audit, fix |
| Writes | whether it changes stored data, and staged or whole |
| Model, effort | as launched |
| Size | files changed, lines added and removed, new files |
| Rounds | local review rounds, gate verdict |
| Findings | count by kind: PR text or claims, real bug, missing test, scope, duplication |
| Rebases | how many another merge forced |
| Stalls | ended on a promise, blocked by the machine, hit a limit; and how it was noticed |
| Cost | tokens and wall time for the delegate and its reviews, where known |
| Note | one line: what a different brief or size would have changed |

## Boundaries

- This skill owns the mandate, the record and the delegate lifecycle.
  `personal-beads` owns Beads; `jamie-merge-gate` owns merge-authority
  verdicts (`PASS` / `ESCALATE`). Required tracking workflows still apply.
- A message to someone outside the team is a draft for Jamie: one
  question each, no internal terms, written for a reader who hasn't
  seen the build. Read what was already sent first.
- Use absolute paths; never `cd` into another repository.
- Bounded, reversible local prerequisite repairs are in scope: verify
  the cause, preserve unrelated work, repeat affected checks, and
  report them. Destructive changes, new access or spending, and
  changes to shared credentials, configuration or services need the
  mandate or Jamie.
