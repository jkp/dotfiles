# coord hook fixtures

- `claude-settings.json`, `codex-config.toml`, `codex-hooks.json`: shaped like tkol's live files on Wednesday (12/2), with
  foreign hooks (push guard, Muxy, personal-beads) and Codex trust entries, under a generic home.
- The v1 wiring every host has before the coord v2 cutover is not a fixture: `tests/coord-hooks.sh` renders it from
  the last v1 commit, to check the upgrade and the rollback.
- `claude-pre-delegate.json`, `codex-pre-delegate.json`: copied from jkp/coord
  `tests/fixtures/hooks/` at `10be5d84` (feat/hooks), which recorded them from the hooks spike, with the home
  paths, session/prompt/turn/tool-use IDs and the scratchpad uid replaced by synthetic ones.
- `claude-post-delegate.json`, `codex-post-delegate.json` (a `mcp__t3_code_direct__delegate_task` result): copied
  from jkp/coord `tests/fixtures/hooks/` at `5e8a656` (feat/hooks), whose README gives their sources, scrubbed the same way.
- `antigravity-hooks.json`, `antigravity-pre-delegate.json`, `antigravity-pre-launch.json`,
  `antigravity-post-delegate.json`: shaped like Antigravity's `hooks.json` and camelCase `toolCall` payloads
  (eager `mcp_t3-code_delegate_task` and deferred `mcp_t3-code_tool_call` for `t3_thread_launch`) observed in T3 Code.
