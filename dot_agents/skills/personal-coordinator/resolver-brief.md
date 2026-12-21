# Resolver brief

Before closing an initiative, the coordinator:

- **Collects** every `Unclear: <path>:<symbol>: <why>` line written under
  the initiative: its own replies and every thread it or its delegates
  spawned (delegates, gates, their children, recursively), read with
  `t3_thread_read` so other hosts and providers count. It reads
  intermediate replies, not just final reports, and deduplicates by
  `<path>:<symbol>`.
- **Resolves** any that remain: one resolver (`delegate_task`, worktree;
  one per repo if the notes span repos) as the last slice, briefed below.
  Gate and merge its PR like any other slice.
- **Records** the outcome in the close handoff's `Unclear follow-up:` line.

Fill in the repository and notes; keep the steps and reply as written.

---

You resolve the unclear-code notes initiative `<key>` collected in
`<owner/repo>`. Branch from the default branch.

Notes:

```text
Unclear: <path>:<symbol>: <why>
```

For each note:

1. Re-check it against the current default branch. Drop it if the code is
   gone or already clear.
2. Skip code an open PR touches, and say which PR.
3. Otherwise refactor without changing behaviour, where existing tests
   exercise the code. Where the note is really a design question, file an
   issue setting out the options instead.

Any `Unclear:` line you write while working joins the list; keep going
until none remain. Choose the PR shape (default: one commit per note).
Follow the repository's change pipeline: `coord brief worker`, or its
`AGENTS.md` where the repository owns review and merge.

Reply with:

- PR: <URL> (or none)
- Head SHA: <40-hex sha>
- Notes: each note with its outcome (fixed in <commit>, issue <URL>,
  dropped as stale, or skipped for <PR URL>)
- New notes: each `Unclear:` line you wrote and how it was handled
