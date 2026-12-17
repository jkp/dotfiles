---
name: wf-triage
description: Run a bounded workflow-triage session that drains open workflow-triage beads, fixes and gates them, deploys every change symmetrically across all hosts using the private fleet deploy runbook, verifies live on every host, and settles cleanly instead of becoming a megathread. Use when Jamie invokes "/wf-triage", "$wf-triage", or asks to triage/fix queued workflow issues.
---

# Workflow triage and fleet rollout (`/wf-triage`)

Run a **short-lived, bounded** coordinator session to drain the
`workflow-triage` queue, ship fixes through `jamie-merge-gate`, deploy every
change symmetrically across the fleet, and settle cleanly when the batch is
done. Never turn a triage thread into a permanent megathread.

## Rule zero: nothing is done until deployed and verified everywhere

A workflow fix merged on GitHub or committed on one machine is **not done**.
Every skill, hook, CLI release, MCP server, or daemon change must be deployed to
**every applicable host** per the private fleet deploy runbook and verified live
before closing its bead.

## Step 1: load the queue, deploy runbook, and mandate

1. Find the `jkp/coord` project's tracker with `personal-beads` project
   discovery (the `coord-beads` workspace beside the `jkp/coord` checkout) and
   set `beads_dir` to it.
2. Load open triage items and the pinned private fleet deploy runbook from the
   shared tracker:
   ```bash
   bd -C "$beads_dir" list --status open --label workflow-triage --json
   bd -C "$beads_dir" list --label workflow-deploy-runbook --status pinned --json
   ```
   Read the runbook in full before planning any deploy — it holds the exact host
   inventory, repo paths, service managers, detached-worktree apply rules, and
   verification commands. (If no `workflow-deploy-runbook` bead exists yet, stop
   and ask Jamie where host deployment topology lives before deploying.)
3. Load `~/.agents/skills/personal-coordinator/SKILL.md` and
   `~/.agents/skills/jamie-merge-gate/SKILL.md`.
4. Open a bounded dated key with
   `coord initiative open workflow-triage-MMDD --title "Drain workflow-triage queue (Month/Day)"`.
   State the one-sentence mandate (items in this batch, `jamie-merge-gate` merge
   authority, symmetric fleet deploy included, external posts require Jamie's
   explicit approval).

If the `workflow-triage` queue is empty, say so in one line, close the key if
registered, and stop.

## Step 2: inspect source threads and group by root cause

- For every queued item that includes a `t3-thread://v2/...` link or thread ID,
  read the relevant tail of that thread with `t3_thread_read` (`view: "activity"`
  when tool/hook calls matter) so fixes target the real root cause, not a guess.
- Group related items by repo/component (`dotfiles`, `coord`, placement/keeper,
  external upstream).
- Close duplicates or already-resolved items with a clear `--reason`.
- Park items that require Jamie's product decision, new credentials, or an
  external issue/PR comment — do not block unblocked fixes on them.

## Step 3: fix, review, and merge

- Follow `personal-coordinator` and `jamie-merge-gate` for every change:
  - Small skill/config/doc fixes can be done directly or delegated; code/daemon
    changes get tests and an independent cross-model review.
  - Every PR passes an independent gate at its exact head, merges as the
    repository's AGENTS.md says, and is unwatched before handback.
  - Never leak private hostnames, IPs, absolute home-directory paths, or tokens
    into public repositories or skills.

## Step 4: deploy symmetrically across the fleet and verify live

Follow the `workflow-deploy-runbook` bead step-by-step for every component
touched in this batch:

- **Dotfiles, skills, hooks and the `coord` pin:** run
  `mise run fleet-deploy <merge sha>` from the dotfiles checkout. It applies
  the commit on every host in `coord.hosts` through a detached worktree, runs
  `mise install` and `coord fleet report` there, and fails unless
  `coord status --fleet` shows every host alike. For a `coord` release, first
  verify its assets for every host's architecture, then bump the pin.
- **Local services / daemons:** sync exact commit to every host, restart each
  host's supervisor (`pitchfork-jobs`, `systemd --user`, etc.), and verify live
  health endpoints / stream subscriptions and clean logs on every host.

If any host is unreachable or a verification check fails, **leave the bead
open**, record the exact deploy gap, and escalate to Jamie.

## Step 5: close beads, report, and settle cleanly

1. Close each fixed and fleet-verified item:
   ```bash
   bd -C "$beads_dir" close <bead-id> \
     --reason "Fixed in <PR/SHA>, deployed and verified live across fleet"
   ```
2. Report concisely to Jamie:
   - items fixed + PR/commit links + live fleet verification proofs (matching
     hashes, versions, daemon states),
   - any parked decisions or external drafts awaiting his go-ahead (batched at
     the end).
3. Once Jamie needs nothing further on this batch (or after he resolves the
   final decision), close the initiative with `Open decisions:` on its own line
   (`none`, or each deferred decision as `<decision> deferred until <review
   trigger>` separated by `; `):

   ```fish
   coord initiative close workflow-triage-MMDD --handoff '<what shipped>.
   Open decisions: none'
   ```

   Then settle the thread with `t3_thread_organize(action="settle")`. Leave future `/wf`
   captures in `coord-beads` for the next fresh bounded batch.
