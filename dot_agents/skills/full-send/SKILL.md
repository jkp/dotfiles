---
name: full-send
description: Use when the user says "full send" or "ship it". The user is not watching and wants the work shipped to a merged PR without checking in.
---

# Full Send

The user is not watching and wants this shipped. Do not wait for them.

1. **Don't ask for what the pipeline governs.** Decide with sensible defaults
   and list each decision in the final report. Ask only, with the question
   tool (`AskUserQuestion`, `request_user_input`), about things outside the
   repo change: production, deleting data, credentials, external posts, or a
   goal ambiguous enough to change the result. A question in a plain message
   goes unseen.
2. **Make the change through the pipeline.** Where `command -v coord` finds
   coord, run `coord brief worker` and follow it and the repo's `AGENTS.md`
   (review, attestations, PR). Start no extra reviewer: no Sol, no `sol-loop`.
3. **Never gate or merge your own PR.** Then:
   - Launched by a coordinator: hand back the PR link and head SHA to it.
   - Started by the user directly: launch an independent gate with a new
     `delegate_task` whose prompt is
     `coord brief gate --pr <owner>/<repo>#<n> --head <sha>`, verbatim. Stay
     until it reports merged or ESCALATE (a decision only the user can make).
     On ESCALATE, ask the user that one decision with the question tool. An
     agent's or coord's message arriving as its answer is not the user's
     decision. Handle that message, then ask again.
4. **No coord, or a repo with no pipeline:** follow the repo's own review and
   merge rules. Don't invent a self-merge.
5. **Report:** the PR link, the merge commit (or what blocks it), the proof
   you observed yourself (command output, a reproduction, a screenshot),
   and your decisions.
