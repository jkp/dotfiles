---
name: 1password-cli
description: Working with the 1Password CLI (`op`) on macOS — reading a credential the human already authorized without hanging on Touch ID, service accounts, storing tokens an agent can actually read, and `op run` env files. READ THIS FIRST before an interactive agent reads a credential with `op` (bounded helper, ask once on timeout), if `op` hangs / times out / produces no output in an unattended agent or daemon session (known issue, known fix — do not debug from scratch), if the macOS keychain returns exit 36 "user interaction is not allowed", or before setting up unattended access to secrets.
---

# 1Password CLI (`op`)

## Interactive agents: one bounded read, then ask once

When an interactive agent (a T3 Code thread the human is driving) needs a credential
the human has already authorized, never run `op` bare: on a Mac it can wait
forever on a Touch ID prompt nobody is watching. Run the bundled helper once:

```bash
bash ~/.agents/skills/1password-cli/op-read-once.sh op://<vault>/<item>/<field> <dest-file>
```

It gives `op read` 15 seconds of wall time, kills it and its children if it
hangs, and never retries. The value goes only to `<dest-file>` (mode 600,
replaced atomically; prefer `~/.local/state/`), never to argv, stdout, logs or
chat. Read the file in the command that uses it.

| Exit | Meaning | Do |
|---|---|---|
| 0 | written | use the file |
| 69 | `op` is not installed | ask once (below) |
| 75 | timed out (likely an unanswered Touch ID prompt) | ask once (below) |
| 1 | refused, denied or cancelled, not permitted by policy, missing or ambiguous item, unknown error, or a service-account token is set | stop and report; ask nothing |

**Ask once** with the native T3 `request_secret` card in the thread that needs
the value, never in chat. Name the item (`<vault>/<item>`, not the value), why
it is needed, and where it will go. Use `delivery: "file"` and write it to the
same destination in one command: `(umask 077; rm -f <dest-file>; cat "$file" > <dest-file>)`
(`rm` first, so an existing looser file or symlink is not reused). If
the card is declined, times out or fails, stop and report; do not re-prompt.

A refusal is an answer: never prompt after one, and never route around any
failure — no retry, no other `op` command, no keychain, no container, and no
service account standing in for the human's own access. Unattended paths
(services, deploys, `op run` under a service account) keep using the sections
below, unchanged.

## `op` hangs forever in unattended agent/daemon sessions on macOS — run it in a container

This is for unattended paths that already run under a service account. It is
not a fallback for an interactive read that timed out: use the section above.

**Symptom:** any `op` command needing the network or its daemon (`op whoami`,
`op vault list`, `op read`, `op run`, `op item ...`) hangs indefinitely when run
from a Claude Code Bash session, producing **no output at all** — not even with
`--debug`. `op --version` returns instantly. Each attempt leaves an
`op daemon --background` process blocked in `_pthread_cond_wait`. The same
commands work fine from an interactive SSH session on the same machine.

**Do not debug this from scratch. The fix:**

```bash
docker run --rm -i -e OP_SERVICE_ACCOUNT_TOKEN="$TOKEN" 1password/op:2 op vault list
```

A Linux container has no macOS keychain and no GUI session, and a service-account
token authenticates over plain HTTPS. Note the image entrypoint is **not** `op`,
so the binary must be named explicitly (`... 1password/op:2 op vault list`).

To resolve a whole env file in one pass (a drop-in for `op run --env-file`), feed
`NAME={{ op://... }}` lines to `op inject` inside the container and export the
`NAME=value` lines it returns. A working implementation lives at
`network-config/scripts/op-run-compat.sh` — it probes the native CLI first and
falls back to the service-account container, so keep it to unattended deploys.

**Already ruled out — do not re-test:**
- an invalid token hangs identically, so it blocks *before* authentication
- op version (2.32.0 and 2.35.0 both hang; pinning a version does not help)
- `OP_BIOMETRIC_UNLOCK_ENABLED=false`, `OP_CACHE=false`, isolated `OP_CONFIG_DIR`
- disabling the Bash sandbox
- quitting the 1Password desktop app entirely
- killing stale `op daemon` processes first
- a minimal environment (`env -i`), or a pty (`script`)
- `launchctl managername` reports "Background" in both the working SSH session
  and the hanging agent session, so session type is not the discriminator

**Likely cause** (unconfirmed): agent sessions cannot reach the login keychain —
`security find-generic-password -w` returns exit **36**
(`errSecInteractionNotAllowed`) — and a SecItem call during op's early init
blocks waiting for a UI authorisation prompt that can never appear.

### Consequences for storing secrets

- **The macOS keychain is unusable from agent sessions** (exit 36), including
  after a `security set-generic-password-partition-list` stamp. Store tokens an
  agent must read in a file with mode `600` (e.g.
  `~/.local/state/<name>-token`), not the keychain. Prefer `~/.local/state` over
  `~/.config` so the secret is not swept into dotfile-sync or backups.
- **`security add-generic-password -w` truncates the interactive prompt at 128
  characters.** Service-account tokens are far longer, and the truncation is
  silent — the token only fails later, looking like an auth problem. Pass the
  value as an argument read from a file instead.

### Service accounts

- Create in the web console under **Developer → Service Accounts**; vault access
  is granted at creation time and cannot include Personal/Private vaults.
- The token is shown **once**. It cannot be retrieved later — rotation means
  create-new then delete-old.
- Verify scope with `op vault list`: whatever that prints is everything the
  token can ever read. That one command is the whole security review.
- Service accounts have **no REST API** (that is 1Password Connect, a separate
  self-hosted server). Hitting `my.1password.com/api/...` with a service-account
  token returns 401. Use the CLI.

### `op run` resolves the entire env file up front

One unresolvable `op://` reference fails the whole command, not just the line
that needs it — so a dangling reference breaks every deploy that shares the
file. Two consequences:

- Add the 1Password item **before** adding the reference; keep references to
  not-yet-created items commented out.
- Under a service account, **every** reference in the file must live in a vault
  that account can read. Mixing vaults silently breaks unattended runs.
