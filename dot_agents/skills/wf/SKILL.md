---
name: wf
description: Quickly flag a coordination, tooling, or agent-workflow issue from the current thread into the shared workflow-triage queue without derailing current work. Use when Jamie invokes "/wf", "$wf", or asks to flag/log a workflow issue in the moment from another thread.
---

# Workflow issue capture (`/wf`)

Capture a workflow, skill, hook, placement, snooze, or tooling issue in seconds
without leaving or derailing the current thread.

## Rule zero: capture only

Do **not** investigate deeply, do **not** edit workflow repos or skills, and do
**not** start a fix from this thread. Record clean forensic context as a
`workflow-triage` GitHub issue in `jkp/coord` and return in one line so the
current thread stays on mission.

## Step 1: gather minimal forensic context (no secrets)

Collect only lightweight facts already at hand (never print tokens or secrets,
never run heavy commands):

- **Host:** `hostname -s`
- **Thread:** `$T3CODE_THREAD_ID` (if in T3). If `t3_thread_read` is available,
  call `t3_thread_read(threadId: "$T3CODE_THREAD_ID", limit: 1)` to get the
  exact verbatim `link` (`[Title](t3-thread://v2/...)`) and model; otherwise
  record `threadId` plus the header of
  `"${T3CODE_CLI_PATH:-t3}" thread show "$T3CODE_THREAD_ID" | head -n 3` when
  available.
- **Coord state:** `coord status` (skip silently if `coord` is absent or slow).
- **What happened:** Jamie's note verbatim plus 2–4 concise bullets from the
  current conversation capturing the concrete symptom, exact tool/hook error or
  misbehaviour, and any relevant file path, PR URL, or timestamp.

## Step 2: file the `workflow-triage` issue in `jkp/coord`

Create one GitHub issue in `jkp/coord` labeled `workflow-triage` (if `gh` is
missing or unauthenticated, tell Jamie in one line and stop):

```bash
gh issue create --repo jkp/coord \
  --label workflow-triage \
  --title "<concise imperative title>" \
  --body-file - <<'EOF'
## Note
<Jamie's note verbatim>

## Source thread
- Link: <verbatim t3-thread:// link, or threadId if unavailable>
- Host: <hostname -s>
- Repo / cwd: <pwd>
- Coord key: <from coord status, or none>
- Flagged at: <UTC ISO timestamp>

## Observed context
- <2–4 concise bullets with concrete symptoms / error lines / PRs>
EOF
```

### Optional ping if a triage coordinator is already active

Check `coord status` for an open `workflow-triage-*` initiative, and read its
owner with `coord initiative show <key> --json` (`owner_thread`).

Only if **all** of these hold — (1) such an initiative is open, (2) its owner is
a different thread from `$T3CODE_THREAD_ID`, and (3) this is not a delegated
child (skip silently there) — send a single one-line `t3_thread_send` with
`freshContext` to that owner:
`New workflow-triage item: <issue-url> — <title>`. If the send fails (for
example, the triage thread is on another host whose `environmentId` is unknown),
ignore the ping error — the GitHub issue is already durable. Otherwise leave it
queued; the next `/wf-triage` thread will pick it up.

## Step 3: one-line reply

Reply to Jamie in **one line** with the created GitHub issue URL and title (plus
whether an active triage thread was pinged), and stop — or continue the thread's
main task if he asked you to keep going.
