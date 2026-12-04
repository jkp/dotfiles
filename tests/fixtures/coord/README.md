# coord hook fixtures

- `claude-settings.json`, `codex-config.toml`, `codex-hooks.json`: shaped like tkol's live files on Wednesday (12/2), with
  foreign hooks (push guard, Muxy, personal-beads) and Codex trust entries, under a generic home.
- `claude-settings-v1.json`, `codex-config-v1.toml`: the first wiring (PostToolUse also on `task_status`,
  `t3_thread_read` and `task_cancel`, and a `UserPromptSubmit` hook), as this branch's templates at `7248abf` rendered
  them over `claude-settings.json` and `codex-config.toml` for a home of `/Users/me`. coord dropped admission on
  Thursday (12/3), so applying over them must leave what a fresh apply gives.
- `claude-settings-v2.json`: the second wiring (a `PreToolUse` hook on `AskUserQuestion`), as this branch's template at
  `2d39898` rendered it over `claude-settings.json`. coord dropped its question gate on Thursday (12/3) too.
- `codex-config-v023.toml`: the v0.2.3 wiring (`onFailure = "block"` on `PreToolUse`, `delegate_task|t3_thread_launch`
  matchers, bare `exec coord hook`), before v0.3 expanded `PreToolUse` matchers and switched the command wrapper to the
  mise shim. Applying over it must upgrade cleanly, and host-off must remove both retired trust hashes byte-for-byte.
- `claude-pre-delegate.json`, `codex-pre-delegate.json`: copied unchanged from jkp/coord
  `tests/fixtures/hooks/` at `10be5d84` (feat/hooks), which recorded them from the hooks spike.
- `claude-post-delegate.json`, `codex-post-delegate.json` (a `mcp__t3_code_direct__delegate_task` result): copied
  unchanged from jkp/coord `tests/fixtures/hooks/` at `5e8a656` (feat/hooks), whose README gives their sources.
- `antigravity-hooks.json`, `antigravity-pre-delegate.json`, `antigravity-pre-launch.json`,
  `antigravity-post-delegate.json`: shaped like Antigravity's `hooks.json` and camelCase `toolCall` payloads
  (eager `mcp_t3-code_delegate_task` and deferred `mcp_t3-code_tool_call` for `t3_thread_launch`) observed in T3 Code.
