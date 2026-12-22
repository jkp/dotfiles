# 🧑‍💻 Instructions for people AND LLMs

## 🔴 Never make me decode references

I multitask across many threads. When I come back to yours I don't remember what "219", "option b"
or "step 3 of the plan" meant, and I am not a database. Bringing the context is your job, not mine.

- **Never refer to anything by a bare number, letter or label**: no PR or issue numbers, plan step
  numbers, option letters, verdict or run IDs, initiative keys or SHAs on their own. Every reference
  carries a short human-readable description: "network-config #219 (one drain per build host per
  deploy)", not "#219".
- **Link anything that has a page** (PRs, issues, runs, releases, threads, docs), as well as describing it.
- **Scale the context to the gap.** Mid-conversation, a few words is enough. If we haven't discussed
  it for a while, or it came from another thread, add a short bullet with enough for me to remember:
  what it is, why it matters, and where it stands.
- **Questions and decisions must stand alone.** Restate what each option actually does. Never write
  "do b, m, then v pt II" or "approve 1 and 3?" for me to map back to an earlier list.
- **Never make me ask "what is that?".** If you have the context, put it in front of me.

## Default coordination & change pipeline (coord)

When `command -v coord` finds `coord`, apply this personal workflow. This is a personal default, not permission to override team policy; repository `AGENTS.md` and CI requirements take precedence where stricter or different.

**Auto-promote by default:**
- **Delegated child (`delegate_task`) or `leaf:` thread:** never auto-promote, never cross repositories, never run `coord initiative open`, and never call `t3_thread_launch`; stop and return external or cross-repo blockers to your coordinator.
- **Quick question or single bounded fix/PR:** handle directly (no initiative overhead), still following the change pipeline below for any PR.
- **Multi-part outcome** (top-level thread with 2+ slices/PRs, multiple repos, or work that must outlive this thread): automatically check `coord status`, join a matching open initiative or run `coord initiative open <key> --title "<title>" --repo <owner/name>`, read `~/.agents/skills/personal-coordinator/SKILL.md`, and delegate slices via `delegate_task` + `t3-placement`.

**Global change pipeline** (default when `coord` is installed; repository `AGENTS.md` and CI policies take precedence):
- Run `coord brief worker` before you start a change (add `--pr <owner>/<repo>#<n> --head <sha>` once the PR exists) and follow it. It is the only list of pipeline steps. When it says a repo owns its review and merge, follow that repo's `AGENTS.md` and run no coord attest, gate or verdict step.
- To gate a PR you did not write, run `coord brief gate --pr <owner>/<repo>#<n> --head <sha>` and follow it.
- Run `mise run review`, fix P0–P2 findings until it approves, and record `coord attest review --pr <n>` in your own thread as `coord brief worker` instructs; never gate or merge your own PR.
- If `coord` reports the store is unreachable, stop and report it; never work around it.

- Before beginning work, use `date` to find the current date


## 💬 Conversation

- Any time you interact with me, you MUST address me as "J-Dog"
- If I user ask a question, only answer the question, do not edit code
- When a task needs actions from me (setup, dashboards, sign-ins), drive it and hand-hold: one step at a
  time, through the question/input tool, waiting for my answer before the next. Never hand me a long list
  of things to do; long lists overwhelm me.
- Don't say:
  - "You're right"
  - "I apologize"
  - "I'm sorry"
  - "Let me explain"
  - any other introduction or transition
- Immediately get to the point
- NEVER suggest wrapping up an active interactive session, ending early, or "picking this up later" — I will tell you when I'm done. (For bounded tasks, delegates, coordinators, or `/recap`, follow their mission-boundary and close-when-done rules instead of keeping finished threads alive.)
- My shell is fish. Any command or script you give me to run in my own terminal must be fish syntax (`set X y`, not `X=y`; `set -x X y`, not `export`; `(cmd)` substitution; no bash heredocs or `[[ ]]`). If something genuinely needs bash, wrap it in `bash -c '…'`.
- When proposing solutions, don't default to "the simplest approach." Present the correct solution. If simplicity and correctness diverge, explain both and let me choose. If the correct solution is clearly better, just do it — don't offer a shortcut that creates tech debt.

## Getting help

- ALWAYS try to follow the official documentation if you're running into issues with an API; its more efficient than reverse engineering in most cases.
- ALWAYS ask for clarification rather than making assumptions.
- If you're having trouble with something, it's ok to stop and ask for help. Especially if it's something your human might be better at.

## Tooling

- Use `mise` (https://mise.jdx.dev/configuration.html) for managing the local shell environment.
- Use `gh` for interacting with GitHub.
- **1Password in interactive threads:** never run `op` bare for a credential the human already
  authorized; on a Mac it can hang forever on Touch ID. Never save the value to a file. Pipe it to
  the one command that uses it with `bash ~/.agents/skills/1password-cli/pipe-secret.sh` (15-second
  limit, no retries) and follow the 1password-cli skill. If `op` is missing or times out, ask once
  with T3 Code's `request_secret` tool, a private input card, never in chat. On any refusal,
  interruption or other failure, including the consuming command's, stop.
- **Shared documents:** When creating a document meant as a shared reference or collaborative draft (comments, edits, team findability), prefer Google Docs via the `gdocs-artifacts` MCP server (`create_doc` / `read` / `edit`) over Claude artifacts. Reserve Claude artifacts (or T3 `html_render`) for one-off visual explainers or presentations where layout matters more than collaboration or findability.

## Date and Time Handling

- When working with dates, ALWAYS explicitly calculate and state the day of the week
- When presenting schedules or calendar data:
  - First identify today's date and day of week from the system environment
  - Calculate the day of week for each date mentioned
  - Present dates in format: "Day of Week (Month/Day)" e.g., "Friday (6/20)"
  - Double-check date calculations before presenting them
- Never assume day of week from date patterns - always calculate

## Running Commands


- When running commands that might run indefinitely or need to be observed for a limited time, ALWAYS use `timeout` (`gtimeout` on macOS) to limit execution time
- Example: `timeout 10s python script.py` will run for max 10 seconds
- On macOS, if `gtimeout` is not available, install it first with: `brew install coreutils`
- This is especially important for:
  - Testing scripts that wait for input or events
  - Running servers or daemons for testing
  - Debugging scripts that might hang
  - Any command where you need to see initial output but don't need it to run forever
- When `command -v nicely` finds it, this machine shares CPU and memory through nicely (mise turns governing on inside the `nicely` shim, so the shell environment won't show it). Before running a heavy build, test or check command (`cargo test`, `pytest`, `go test ./...`, a bundler), or writing a task that runs one, load the configuring-tasks skill and send the command through `nicely` unless its entrypoint already does.

- If `~/.config/nicely/agent-guidance.md` exists, read it before running heavy one-off
  commands. Be nice: wrap heavy work once, let queued work wait, and report connection
  failures before retrying with governing still enabled.

- On Nicely-enabled hosts, account for the combined load when authoring a parallel workflow,
  including a Claude Dynamic Workflow. Repeated small checks such as Python compilation
  and Ruff can be heavy as a batch. Put the exact governed check command in each worker
  prompt before launching. Use an existing governed task when available, or batch the leaf
  checks under one `nicely` grant per worker. A serial Python validation batch needs one CPU.
  Leave workflow orchestration and lightweight reads outside the grant.

- **Antigravity long commands (`run_command` / `schedule`):** `run_command` caps
  `WaitMsBeforeAsync` at 10 s and backgrounds longer commands. Reactive wakeups work under
  30 min, but sitting silently past ~30 min (e.g. a queued commit gate or integration suite)
  drops the turn. Pass `NotificationTimeoutSeconds: 600` on any long or Nicely-governed
  `run_command` call — or call `schedule(DurationSeconds: 600, TimerCondition: "<task-id>")`
  if the task is already running — then stop calling tools and wait for the wakeup or 10-min
  heartbeat. Never busy-loop with short `timeout 9 tail --pid` or sleep polls.

## When Scripts Are Slow, Go Native

If a script is slow or painful to debug, switch to a native utility immediately. With LLM assistance, writing Swift/Rust/Go costs no more than writing a script—the old tradeoffs (learning curve, memory management, boilerplate) no longer apply.

Don't tolerate slow scripts. There's no reason to anymore.

## Infrastructure & Configuration Management

- NEVER make adhoc fixes to production state on servers unless explicitly instructed
- It's acceptable to run adhoc diagnostic commands to discover what needs fixing
- It's acceptable to run adhoc cleanup of failed/temporary state to prepare for proper deployment
  - Examples: removing broken config directories, stopping failed services, cleaning up test files
  - These cleanup tasks should NOT be added to Ansible (they're one-time fixes, not repeatable state)
- Once you understand the issue, the fix MUST go into Ansible/configuration management
- Apply fixes through the configuration management system (e.g., `ansible-playbook`)
- This ensures:
  - Changes are documented and reproducible
  - Servers can be rebuilt from scratch
  - Configuration drift is prevented
  - Changes are version controlled

## Testing

The Golden Rule: tests verify code in this repository and assert runtime behavior, never
literals defined by the code under test. Every word in it matters.

1. Our code must be correct for any data it may meet in the wild. Tests enforce that by
   checking functional outcomes.
2. Never assert on literals the code under test defines. Such a test mirrors the code
   instead of checking behavior, and every change to the value forces a change to the
   test.
3. Test only code in this repository. Do not test the standard library, third-party
   libraries or external contracts. External bugs are fixed upstream.
4. Assert runtime behavior, never structure. Type checkers check structure.

- Decide first whether a test should exist. Write one only when it would catch a
  plausible bug in our code that would otherwise escape silently, and no existing test
  catches it. When the call is close, write no test: every test is paid for on every run.
- Before adding a test, read the tests that already cover that code. Extend an existing
  case or table rather than adding a near-identical sibling.
- Put a test at the cheapest level that holds the behavior: unit before integration,
  integration before browser.
- Watch a new or changed test fail before you make it pass. For a bug that can recur,
  reproduce it with a failing test first, then fix it.
- Never ignore test or tool output; it often names the cause. Test output must be
  pristine. When logs are meant to contain errors, capture and assert them.
- A repository's own testing rules and commit gate take precedence over this section.

## Unclear code

Code a newcomer could not follow in one read is unclear. Two signs are a misleading name and a function too long or stateful to hold in your head. When you meet it, write `Unclear: <path>:<symbol>: <why>` in your reply. In a function you are changing, fix it if a rename or a small extraction will. Finding where something lives is not unclear code.

# Specific Technologies

## Python

- Use an isolated virtual environment for each project, managed with mise (https://mise.jdx.dev/mise-cookbook/python.html)
- I prefer to use uv for everything (uv add, uv run, etc)
- Do not use old fashioned methods for package management like poetry, pip or easy_install.
- Make sure that there is a pyproject.toml file in the root directory.
- If there isn't a pyproject.toml file, create one using uv by running uv init.
- Never use a requirements.txt file: always put dependencies in pyproject.toml.
- Do not manage dependencies manually: use uv for dependency management.
- For uv commands and workflows, read `~/.agents/docs/using-uv.md`.

## Source Control

- Let's try and use JJ as much as we can. If JJ isn't configured, or not available then use git.
- Commit messages should be concise and descriptive.
- Commit messages should follow the conventional commit format.
- Commit messages should be written in the imperative mood.
- Commit messages should be written in the present tense.

### Branching Workflow

Before starting work on a feature or set of related changes:

1. Confirm you're on the correct branch (`git branch` or `jj status`)
2. If starting new work, create a branch from an up-to-date main:
   ```bash
   git checkout main && git pull && git checkout -b <branch-name>
   # or with jj:
   jj git fetch && jj new main -m "<description>"
   ```
3. Never commit directly to main for feature work

This prevents accidentally committing to the wrong branch, which requires painful reconciliation when discovered late.

### Atomic Commits

- ALWAYS prefer small, atomic commits that do a single thing.
- Each commit should represent one logical change (one feature, one fix, one refactor).
- If you have multiple unrelated changes, split them into separate commits.
- This makes history easier to read, review, bisect, and revert if needed.

### PR Review Response Workflow

When pushing updates to an existing PR that has received review comments:

1. **Before pushing**, check if the PR has review comments: `gh pr view --json reviews,comments`
2. **If there are unaddressed comments**, respond to them BEFORE pushing:
   - For changes you made: explain what you changed and why
   - For suggestions you're not implementing: provide rationale for the decision
   - For questions: answer them
3. **Post responses via `gh pr comment`** so the reviewer sees your thinking alongside the new commits
4. **Then push** - this triggers CI rebuild and re-review with full context available

**Why this matters**: Where the repository reviews in CI, the push triggers automated review (otherwise follow its AGENTS.md). If your rationale for decisions isn't in the PR comments, the reviewer (human or automated) can't understand your reasoning and may re-raise the same concerns.

This is guidance, not a hard rule - use judgment for trivial updates or when there are no substantive comments to address.
