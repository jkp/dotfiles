---
name: 1password-cli
description: The 1Password CLI (`op`) on macOS. READ THIS FIRST before an interactive agent reads a credential with `op`: pipe it through the bounded helper so Touch ID cannot hang it and no copy is kept. Also covers unattended agent or daemon sessions where `op` hangs with no output (known issue, known fix; do not debug from scratch), keychain exit 36 "user interaction is not allowed", service accounts, storing tokens an agent can read, and `op run` env files.
---

# 1Password CLI (`op`)

## Interactive agents: one bounded read straight into the command that needs it

When an interactive agent (a T3 Code thread the human is driving) needs a
credential the human has already authorized, never run `op` bare: on a Mac it
can wait forever on a Touch ID prompt nobody is watching. Never save the value
to a file either. Pipe it into the one command that uses it, with the bundled
helper:

```bash
bash ~/.agents/skills/1password-cli/pipe-secret.sh op op://<vault>/<item>/<field> -- <command> [args...]
```

The helper runs `op read` once, with a 15-second wall limit. A hung `op` and its
children are killed at the limit, and there are no retries. The value is read
into memory, never onto disk. `<command>` runs only after a complete, successful
read, and gets the value on stdin only, never in argv or the environment. The
helper prints nothing of it. `<command>` must read the secret from stdin and
must not echo it. If no command can take the secret on stdin, stop and say so.
Never fall back to argv, an environment variable or a file.

| Exit | Meaning | Do |
|---|---|---|
| 0 | `<command>` ran with the value and succeeded | done |
| 69 | `op` is not installed | ask once (below) |
| 75 | `op` timed out (likely an unanswered Touch ID prompt); `<command>` did not run | ask once (below) |
| 1 | refused, denied or cancelled; not permitted by policy; missing or ambiguous item; unknown error; a service-account token is set; or `<command>` failed (whatever its own exit status) | stop and report; ask nothing |
| 130 | interrupted; `op` or `<command>` was stopped | stop |
| 64 | bad arguments | fix the call; this is not a refusal |

**Ask once** with T3 Code's `request_secret` tool, which shows the human a
private input card in the thread that needs the value. Never ask in chat. Name
the item (`<vault>/<item>`, never the value), why it is needed, and what will use
it.
- If a T3 tool consumes it, keep the default delivery: the tool returns a
  one-use `secretRef`. Pass the ref to that tool directly.
- If a shell command consumes it, use `delivery: "file"`. Pass the one file
  path the card returns, as is, to the helper:

  ```bash
  bash ~/.agents/skills/1password-cli/pipe-secret.sh file <path> -- <command> [args...]
  ```

  The helper accepts only a fresh T3 request file directly inside T3 Code's
  own request directory, `${T3CODE_HOME:-~/.t3}/userdata/secrets/files`,
  resolved through symlinks. The file needs a 32-hex-character name, mode 600
  and a single link, must be at most 60 minutes old, and must sit in a mode-700
  directory, all owned by you. Any other path or layout is refused, and the
  file is neither read nor deleted (exit 1): stop. The helper opens the file,
  checks it is still the one it checked, and deletes it before `<command>`
  starts, so no copy remains whether `<command>` succeeds, fails or is
  interrupted. Never `cat`, copy or `rm` the file yourself.
- If the card is declined, times out or fails, stop and report. Never prompt
  again, and never prompt after exit 1 or 130.

**Retention outside our control.** T3 keeps an answered value in its own store
(`~/.t3/userdata/secrets`) until a tool consumes the `secretRef` or the file is
delivered, and drops it after 24 hours either way. If the file path can't be
handed to the helper, the file stays until T3's hourly sweep removes it, up to
about 25 hours later. Say so when you stop. Neither T3 nor 1Password promises
anything about its own caches, logs or daemon memory. `<command>` keeps
whatever it does with the value.

A refusal is an answer: never prompt after one, and never route around any
failure. That means no retry, no other `op` command, no keychain, no container,
and no service account standing in for the human's own access. Unattended paths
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
