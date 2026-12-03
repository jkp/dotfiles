# coord hook fixtures

- `claude-settings.json`, `codex-config.toml`, `codex-hooks.json`: shaped like tkol's live files on Wednesday (12/2), with
  foreign hooks (push guard, Muxy, personal-beads) and Codex trust entries, under a generic home.
- `claude-pre-delegate.json`, `claude-ask.json`, `codex-pre-delegate.json`: copied unchanged from jkp/coord
  `tests/fixtures/hooks/` at `10be5d84` (feat/hooks), which recorded them from the hooks spike.
- `codex-post-task-status.json` (a `mcp__t3_code_direct__task_status` result) and `claude-post-thread-read.json`:
  copied unchanged from jkp/coord `tests/fixtures/hooks/` at `782b79a` (feat/hooks), whose README gives their sources.
- `claude-post-task-cancel.json`, `codex-post-task-cancel.json`: **derived** from coord's `claude-post-delegate.json` and
  `codex-post-task-status.json` (same sessions and tasks), with the tool set to `task_cancel`, a neutral `reason`, and
  the result `{"taskId": …, "status": "cancel_requested"}`, the shape T3 returned to a real Claude `task_cancel` call
  on tkol. That call's task id and reason came from another project, so they aren't copied here.
