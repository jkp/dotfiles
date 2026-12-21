---
name: recap
description: Report where this session actually stands against its original goal and whether it is safe to settle or archive. Use when the user says "recap", "/recap", "where are we", "status", "what's the state of this", "can I close this", "is this done", or returns to a session after being away — including weeks later. Refreshes stale external state first (PR, CI, background jobs, coord keys, linked threads), separates in-scope work from out-of-scope discoveries so finished threads settle instead of growing into megathreads, and starts no new work.
---

# Recap

You have been away from this session, or the user has. Assume everything you
remember about external state is stale.

## Rule zero: start nothing

A recap changes nothing. No edits, no commits, no pushes, no new tasks, no
filing findings, no "while I'm here let me just fix". Read-only commands only.
If in-scope work remains, it goes in **Next** as a proposal; if out-of-scope
discoveries exist, they go in **Out-of-scope discoveries** for capture or
discard — never as a diff or a reason to keep this thread alive. The user will
tell you to go.

## Step 1: refresh (a minute or two, not a research project)

Re-check anything with a real-world state that can move without you. Only what
this session actually touched — skip a line if it doesn't apply, don't go
hunting for things to check:

- **Branch/PR** — `git status -sb`, `git log --oneline -5`, and if there's a PR:
  `gh pr view --json number,title,state,isDraft,mergeable,statusCheckRollup,reviews,comments`
- **CI** — `gh pr checks` / `gh run list -b <branch> -L 3`. Failing? Get the reason:
  `gh run view --log-failed`.
- **Jobs you started** — background shells, running subagents/delegates, PR
  watches, deploys, long test runs. Check them, don't assume they finished clean.
- **`coord` & T3 ownership** *(when `coord` is installed and inside a T3 thread)* —
  `coord status` (any open initiative owned by this thread must be closed before
  settling; `coord initiative show <key>` for its record).
- **Linked threads / tickets** — any thread, GitHub issue, or ticket referenced
  in this session. Someone may have replied.
- **Working tree** — uncommitted or stashed changes you forgot about.
- **Overtaken by events** — this session may be weeks old. Did the PR merge?
  Was the branch deleted? Has someone else fixed it on main
  (`git log origin/main --oneline -10 -- <paths>`)? Is the file you were
  editing gone or rewritten? Work can finish, or become moot, without you.

Run the independent checks in one batch.

## Step 2: report six short sections

### 1. Goal — in the user's words (and mission-drift check)
Quote or closely paraphrase what they originally asked for — not your
restatement of it, and not what the thread wandered into. If the user
explicitly redirected the goal, say so: "started as X, you redirected to Y."
If the original goal is already met and later turns chased adjacent issues,
call that drift out explicitly.

### 2. Status — and the evidence
For each in-scope workstream: what state it's in, and *what proves it*. Name
the artifact — PR number, check name, commit sha, log line, URL.

**Unit tests passing does not count as proven.** Nor does "the code looks
right", "it compiles", "I implemented it", or a green lint. Proof is: it ran
end to end, in something resembling the real environment, and someone observed
the outcome. Say which one you have:

- **Proven** — ran it, saw it work. Name where.
- **Implemented, unverified** — code exists, nothing exercised it for real.
- **In flight** — running now. Say what and where the result will appear.
- **Untouched** — in scope, not started.

Prefer "implemented, unverified" over rounding up. Rounding up is the failure
mode this whole skill exists to prevent.

### 3. Blocked on — person or machine (in-scope only)
Only list blockers standing in the way of the **§1 Goal**, split into two:

- **Blocked on you (the user)** — a decision, approval, credential, or merge
  only they can do. State the question in one line, with your recommendation if
  you have one.
- **Blocked on technical** — failing test, missing dep, broken env, upstream
  outage, flake. State what's stuck and the leading hypothesis.

Nothing blocking §1? Say "nothing blocked."

### 4. Next — strictly in-scope, marked `[me]` or `[you]`
Short list, ordered, nothing speculative. Mark every item **[me]** or
**[you]**. An item that needs the user is not on your list.

**Mission boundary:** `Next` may ONLY include steps strictly required to finish
and prove the **§1 Goal** — or, once §1 is done, the closeout steps to settle
this thread. **Never** put out-of-scope follow-ups, TODOs, or adjacent bugs in
`Next: [me]`. A finished thread closes; it does not recruit new work.

### 5. Out-of-scope discoveries — do NOT work here
Surface loose ends the session generated that are *outside* the §1 Goal — the
TODO you left, the flaky test you worked around, the ugly code you noticed in
passing, the follow-up idea. Omit or write "none" if there aren't any.

For each item, recommend one disposition:
- **Record** — worth keeping outside this transcript (via a GitHub issue
  or a durable doc/memory note), or
- **Drop** — low value / not worth tracking. Default to dropping minor nits
  rather than hoarding everything.

Out-of-scope discoveries are NEVER a reason to keep this thread open or expand
its mandate.

### 6. Disposition — safe to settle / archive?
End with an explicit verdict. One of:

- **✅ Safe to settle** — §1 goal is met and proven, nothing in-scope is
  unfinished, no open `coord` keys / active PR watches / running jobs remain,
  and nothing of value lives only in scrollback.
- **📦 Ready to settle — capture/closeout first** — §1 goal is finished and
  this thread should **stop**, not chase more work; either N items in §5 need a
  record-or-drop call before they evaporate, or an owned `coord` key / watched
  PR still needs closing. Offer the exact closeout action without running it
  (rule zero).
- **🔀 Moot — superseded** — someone else shipped it, the branch merged, or the
  problem stopped existing. Say what overtook it and how you know; offer to
  close any owned `coord` key and settle without running it (rule zero).
- **🚧 Live — do not settle** — the **§1 Goal itself** is unfinished, has an
  open PR, a running job, an open `sub:` stream, or an unanswered decision
  blocking §1. One line on what keeps §1 open. **Items in §5 never make a
  thread `🚧 Live`.**

**The settle test is mission completion + durability.** A thread is ready to
close as soon as its §1 Goal is met (or moot) and every surviving artifact or
decision worth keeping exists outside scrollback (a merged commit, a
GitHub issue, a doc, or a message).

**When the user says to close/settle (after a recap):**
1. Flush only the §5 items the user wants to keep (e.g. a GitHub issue or doc) and drop the rest.
2. Unwatch any watched PRs (`unwatch_pull_request`, in T3).
3. Close any initiative this thread owns, with a handoff that has separate
   `Open decisions:` and `Unclear follow-up:` lines.

   ```fish
   coord initiative close example --handoff 'Delivered the reviewed changes.
   Open decisions: none
   Unclear follow-up: none'
   ```

   List every still-open decision from §5 as
   `<decision> deferred until <review trigger>`, separated by `;`. A
   coordinator first resolves `Unclear:` notes as `personal-coordinator`
   says. `Unclear follow-up:` is `none` or what was resolved.
4. Settle the thread (`t3_thread_organize(action="settle")`) — or report safe to archive outside T3.

## Shape

Terse. Sections, not prose. A recap is for orienting in fifteen seconds, so
lead with what changed since they last looked, and land the summary at the
bottom (below). If the session is one small workstream, keep each section to a
few lines; if it's several, group by workstream.

For coordinator threads or multi-workstream sessions, also render a compact
**visual orientation map** (Goal → stages/workstreams with **Shipped**,
**In flight**, **Needs call**, **Parked** status and PR/artifact pills) via
`html_preview` → `html_render` in T3 Code (or a compact stage table outside
T3) so the user regains global context in seconds. Keep single-task recaps
text-only.

If the session is genuinely old, lead with the verdict too — weeks later,
"this merged in July, nothing outstanding" is the whole answer and the six
sections can be two lines each.

## The last thing on screen

A recap prints to a terminal or thread; the user's eyes land at the *bottom*.
So the summary goes last, after everything else — not at the top where it
scrolls away. Close every recap with exactly this block and nothing after it:

```
**TL;DR** — <verdict emoji + name> · <the one fact that matters>
<one line: what actually happened against the §1 goal, in plain words>
Next: [me] <first in-scope action or closeout step, or "nothing"> · [you] <what needs them, or "nothing">
```

Three lines. Readable alone by someone who scrolled past the rest. Rules:

- Line 1 repeats the §6 verdict verbatim — that's the point of the block.
- If anything in §1 is unproven or unverified, it goes in line 1, not buried
  above. "✅ Safe to settle" on line 1 while line 2 admits it was never
  verified is the one unforgivable recap bug.
- When §1 is done (`✅`, `📦`, or `🔀`), `[me]` may ONLY be `nothing` or the
  closeout action (`capture approved findings, close keys & settle`) — never a
  proposal to start new work in this thread.
- `[you]` is "nothing" or a real ask (e.g. which §5 findings to record vs drop,
  or an approval blocking §1), never filler.
- Nothing follows the TL;DR. No sign-off, no extra offer, no trailing question.

## Refusals

- Asked to recap and act in the same breath? Recap first, in full, then act.
- Can't verify something (auth expired, no network, job vanished)? Say
  "unverified: <reason>" — never fill the gap with what you remember.
- Can't establish the settle verdict because a check failed? Default to
  **🚧 Live** and name the unverified check. Never guess "safe."
- Asked "is this done?" — that's a recap. Run the whole thing, not just §6.
