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

1. Resolve `beads_dir` from `~/.config/coord/config.toml`:
   ```bash
   raw=$(sed -n 's/^beads_dir[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' ~/.config/coord/config.toml)
   beads_dir="${raw/#\~/$HOME}"
   ```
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
4. Register a bounded dated key via `coord register --initiative workflow-triage-MMDD --what "Drain workflow-triage queue (Month/Day)"`,
   rename the thread to `◆ Workflow fixes (<Day> <M/D>)`, and leave it unpinned.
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
  - Every PR passes exact-head CI + independent gate review, records its verdict
    and sampling counter in the repository's sampling log (`jamie-merge-gate`
    `GATE.md` §6), arms auto-merge on the reviewed head (or merges directly with
    `--match-head-commit` where auto-merge is unavailable), and is unwatched
    before handback.
  - Never leak private hostnames, IPs, absolute home-directory paths, or tokens
    into public repositories or skills.

## Step 4: deploy symmetrically across the fleet and verify live

Follow the `workflow-deploy-runbook` bead step-by-step for every component
touched in this batch:

- **Dotfiles / skills / hooks:** apply via a temporary detached worktree at the
  exact merge commit on **every host** (never checkout, reset, or fast-forward
  `~/.local/share/chezmoi` directly, so active feature branches are preserved).
  Verify byte-identical SHA-256 hashes on every deployed file and verify skill
  symlinks resolve on every host.
- **CLI releases (`coord`, etc.):** verify release assets for every host arch,
  bump the pin, apply, run `mise install`, and confirm matching `--version` on
  every host.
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
   final decision), run `coord close main:workflow-triage-MMDD` and settle the
   thread with `t3_thread_organize(action="settle")`. Leave future `/wf`
   captures in `coord-beads` for the next fresh bounded batch.
