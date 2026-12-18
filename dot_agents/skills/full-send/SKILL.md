---
name: full-send
description: Trigger this if the user says 'full send'. Take the work end-to-end autonomously through the repo's own change pipeline (coord where installed), without stopping to ask.
---

# Full Send

The user said "full send" because they are not watching this thread. Finish
the work end-to-end on your own; your updates go unread until long after you
stop. If they did not clearly ask for "full send", do not assume this autonomy.

## What the grant covers

- Use whatever test methods proof needs (running the app or a dev server,
  browser automation, simulators, screenshots, computer use) without asking
  first. This replaces any ask-first or leave-testing-to-the-user rule for
  this task only. Rules about *how* to test still apply, and so does the
  repo's bar for keeping permanent tests.
- Force-push the PR's own branch with `--force-with-lease` after a rebase.

It does not cover production changes, deleting data, work outside the repo,
closing PRs, force-pushing other branches, or bypassing a harness approval
prompt.

## Who owns review, gating and merge

**When `command -v coord` finds coord:** the pipeline belongs to
`coord brief worker` and the repo's `AGENTS.md`. Run `coord brief worker`
before you start and follow it exactly: its review step (`mise run review`
until it approves), its attestations and its PR risk-profile block. Then hand
back the PR link and head SHA and stop. Never gate, verdict or merge your own
PR, and never start an extra reviewer (no Sol, no `sol-loop`, no review
council) on top of the pipeline. Where the brief says a repo owns its review
and merge, follow that repo's `AGENTS.md` instead.

**Only where no pipeline exists** (no coord, or a repo whose `AGENTS.md`
defines none): review with `mise run review` or the repo's own review command,
never `sol-loop`. File the PR with `file-pr`, babysit it with `babysit-pr`, and
merge yourself only when the merge gate below passes.

## Steps

1. **Finish the change** with the smallest change that works. Branch first if
   you are on the default branch.
2. **Prove it.** See "Proof".
3. **Review, PR and hand-off** as the section above says.
4. **Report**: the PR link and head SHA (and merge commit, if you merged),
   your proof, and each decision you made for the user.

Stay active until step 4. If checks or bots are pending, wait with a watcher
so something wakes you (`watch_pull_request` in T3 Code) instead of ending the
turn; `unwatch_pull_request` before you stop.

## Proof

Evidence you observed yourself in this session: command output, a
reproduction, a screenshot.

- Reproduce the failure, fix it, then watch the same reproduction pass.
- Run the checks the repo's CI runs.
- A temporary failing-then-passing test is valid proof; delete it unless it
  clears the repo's testing bar. Record ephemeral proof in the PR's
  Verification note (`Tests kept: none` is fine).
- For UI and runtime behaviour, run the app and look. Mocked tests do not
  prove the user experience.

If you cannot prove a change, you do not have full confidence: ask.

## Merge gate (no-pipeline repos only)

On the latest commit: proof covers the whole diff, required checks are green,
review findings are fixed or dismissed with a written reason, no human review
requests changes, and the branch is up to date and mergeable. Merge with the
repo's usual method through branch protection; never `--admin`, `--auto` or
other bypasses.

## Asking the user

A question in a normal message goes unseen. Use the harness's question tool
(`AskUserQuestion` in Claude Code, `request_user_input` in Codex) with all the
context in it: the PR link, what blocks you, and the options with your
recommendation first. Ask only when you cannot prove the change, the pipeline
or merge gate cannot pass and you cannot fix that, the next step is outside the
grant, the goal is ambiguous in a way that changes the result, or another PR
makes this one obsolete. Decide everything else yourself and list the
decisions in the report. With no question tool or no answer, leave the PR
unmerged and start your final message with the question.
