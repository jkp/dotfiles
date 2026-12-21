# Resolver brief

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
