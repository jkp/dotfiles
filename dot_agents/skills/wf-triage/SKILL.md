---
name: wf-triage
description: Run a bounded workflow-triage session that drains open workflow-triage GitHub issues in jkp/coord, fixes and gates them, deploys every change symmetrically across all coord hosts via mise run fleet-deploy, verifies live on every host, and settles cleanly instead of becoming a megathread. Use when Jamie invokes "/wf-triage", "$wf-triage", or asks to triage/fix queued workflow issues.
---

# Workflow triage and fleet rollout (`/wf-triage`)

Run a **short-lived, bounded** coordinator session to drain the
`workflow-triage` queue in `jkp/coord`, ship fixes through `jamie-merge-gate`,
deploy every change symmetrically across the fleet, and settle cleanly when the
batch is done. Never turn a triage thread into a permanent megathread.

## Rule zero: nothing is done until deployed and verified everywhere

A workflow fix merged on GitHub or committed on one machine is **not done**.
Every skill, hook, CLI release, MCP server, or daemon change must be deployed to
**every applicable host** and verified live before closing its issue.

## Step 1: load the queue and mandate

1. Load open triage issues from `jkp/coord`:
   ```bash
   gh issue list --repo jkp/coord --label workflow-triage --state open --json number,title,body,url
   ```
2. Load `~/.agents/skills/personal-coordinator/SKILL.md` and
   `~/.agents/skills/jamie-merge-gate/SKILL.md`.
3. Open a bounded dated initiative with
   `coord initiative open workflow-triage-MMDD --title "Drain workflow-triage queue (Month/Day)" --repo jkp/coord`
   (repeat `--repo <owner/name>` for any other repos in the batch, such as `jkp/dotfiles`).
   State the one-sentence mandate: which queued issues are in this batch,
   that merges follow `jamie-merge-gate`, that every change deploys across the
   fleet, and that external posts require Jamie's explicit approval.

If the `workflow-triage` queue is empty, say so in one line, close the key if
registered, and stop.

## Step 2: inspect source threads and group by root cause

- For every queued issue that includes a `t3-thread://v2/...` link or thread ID,
  read the relevant tail of that thread with `t3_thread_read` (`view: "activity"`
  when tool/hook calls matter) so fixes target the real root cause, not a guess.
- Group related items by repo/component (`dotfiles`, `coord`, placement/keeper,
  external upstream).
- Close duplicates or already-resolved issues with
  `gh issue close <n> --repo jkp/coord --comment "<reason>"`.
- Park items that require Jamie's product decision, new credentials, or an
  external issue/PR comment — do not block unblocked fixes on them.

## Step 3: fix, review, and merge

- Follow `personal-coordinator` and `jamie-merge-gate` for every change:
  - Small skill/config/doc fixes can be done directly or delegated; code/daemon
    changes get tests and an independent review by a separate thread from
    the author. Place that reviewer as `personal-coordinator` describes:
    `choose_delegate_environment` with `role: reviewer` and
    `excludeFamilies: ["codex", "<builder-family>"]`, and only on
    `unavailable` retry with `["codex"]`; on `needsClone: true`, follow its
    `needs-clone.md` setup.
  - Every PR passes an independent gate at its exact head, merges as the
    repository's AGENTS.md says, and is unwatched before handback.
  - Never leak private hostnames, IPs, absolute home-directory paths, or tokens
    into public repositories or skills.

## Step 4: deploy symmetrically across the fleet and verify live

- **Dotfiles, skills, hooks, and the `coord` pin:** every host in
  `.chezmoidata.yaml` `coord.hosts` applies dotfiles `main` itself within 5
  minutes of a merge (`dotfiles-apply`: detached-worktree `chezmoi apply`,
  `mise install`, `coord fleet report --applied dotfiles=<sha>`). After the
  merge, run `mise run fleet-deploy <sha>` from the `jkp/dotfiles` checkout: it
  applies here, then waits until every host with coord store access (`true` in
  `coord.hosts`) reports `<sha>` or a descendant applied, and fails at once,
  naming host and key, when one of them records a dotfiles failure during the
  deploy. fleet-deploy lists the hosts without store access; check those by
  hand. `coord status --fleet` shows every host's applied dotfiles commit and
  its outstanding apply failures (`failed.dotfiles` and its dedupe key) until a
  later apply succeeds. When an apply fails, `dotfiles-apply` also exits
  non-zero once per error (on tkol, the macOS host, the pitchfork job then posts a
  notification) and starts one local T3 repair thread. The host's
  `~/.local/state/dotfiles-apply/failed` says why. For
  a `coord` release, first verify its assets for every host's architecture, then
  bump the pin.
- **Local services / daemons:** check `jkp/network-config` (and
  `.chezmoidata.yaml` `coord.hosts` for coord hosts) as the source of truth for
  host and service inventory; if a service's host inventory or supervisor is
  unclear or missing, stop and ask Jamie rather than guessing. Sync the exact
  commit to every applicable host, restart each host's supervisor
  (`pitchfork-jobs`, `systemd --user`, etc.), and verify live health endpoints /
  stream subscriptions and clean logs on every host.

If any host is unreachable or a verification check fails, **leave the issue
open**, record the exact deploy gap, and escalate to Jamie.

## Step 5: close issues, report, and settle cleanly

1. Link PRs with `Refs jkp/coord#<n>` (never `Fixes`, so GitHub does not
   auto-close the issue on merge before fleet deploy and live verification
   pass), then close each fixed and fleet-verified issue explicitly:
   ```bash
   gh issue close <n> --repo jkp/coord \
     --comment "Fixed in <PR URL>, deployed <sha>, verified live across fleet (<verification proof>)."
   ```
2. Report concisely to Jamie:
   - items fixed + clickable PR/issue/commit links + live fleet verification
     proofs (matching hashes, versions, daemon states),
   - any parked decisions or external drafts awaiting his go-ahead (batched at
     the end).
3. Once Jamie needs nothing further on this batch (or after he resolves the
   final decision), resolve `Unclear:` notes as `personal-coordinator` says, then
   close the initiative. `Open decisions:` goes on its own line: `none`, or each
   deferred decision as `<decision> deferred until <review trigger>` separated
   by `; `. `Unclear follow-up:` goes on the next: `none`, or what was resolved
   with links.

   ```fish
   coord initiative close workflow-triage-MMDD --handoff '<what shipped>.
   Open decisions: none
   Unclear follow-up: none'
   ```

   Then settle the thread with `t3_thread_organize(action="settle")`. Leave
   future `/wf` captures in `jkp/coord` GitHub Issues (`workflow-triage`) for
   the next fresh bounded batch.
