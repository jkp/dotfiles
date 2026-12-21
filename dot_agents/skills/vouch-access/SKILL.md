---
name: vouch-access
description: Ask the human approver to let you run one command on a vouch target machine, approved on their phone, including `coord inbox send` to leave one line for your coordinator's thread when you have no T3 link back. Use only when a task cannot finish without it, and never to get around a denial, a timeout or a missing approval.
---

# Asking for access to a machine with vouch

`vouch ssh <target>` asks the approver, on their phone, to let this machine run **one command** on
a vouch target. They see the exact command, your reason and your thread link, and approve or deny.
The approval covers that exact request: command, reason, target and window. On approval `vouch`
runs the command once through the broker (vouchd, the service that asks for approval and carries
the connection) and exits with its exit code. Nothing else changes hands: no shell, no key you
keep, no second command. One approval runs one command once, and never after its window; a
connection that drops needs a new approval.

`<target>` is a vouch target alias that your task, your coordinator or the approver named for
this work. Never guess one, take one from another task, or try another alias when one fails. A
target may be reached through other aliases (a transport, for example); they are not for you.

The target's configuration decides which account runs the command; nothing you send can choose
it. It may be a restricted account with nothing of its own, or the approver's own account. On the
approver's own account the command can read, change and delete their files and use their keys
and logins, and what it changes stays changed. Assume that is the case. That is why the rules
below are strict.

## When to ask

Ask only when all of these hold:

- the task needs something that exists only on that machine (a log, a process list, a service's state);
- you cannot get it another way: a repo, a PR, CI, the coordination store (`coord status`), a status page, or asking the approver in the thread;
- one non-interactive command answers it.

Do not ask for convenience, for exploration, or "in case". If the fix belongs in configuration
(dotfiles, Ansible), find the cause with the smallest read-only command, then change the
configuration through a PR. Never fix the machine's state through vouch unless the approver asked
for exactly that.

## How to ask

```sh
vouch ssh <target> --minutes 2 --why "<one plain sentence: what you need and why>" \
  --thread "https://github.com/<owner>/<repo>/pull/<n>" -- '<one command>'
```

With no safe https link to give, leave `--thread` out:

```sh
vouch ssh <target> --minutes 2 --why "<one plain sentence: what you need and why>" -- '<one command>'
```

- **Minimal command.** The smallest read-only command that answers the question. Put it in one
  quoted string; it runs under `/bin/sh -c` with a clean environment (a minimal `PATH` such as
  `/usr/bin:/bin:/usr/sbin:/sbin`, no login shell or startup files), no input, no terminal and no
  sudo. Name anything outside that `PATH` by its full path, and do not rely on the working
  directory. Printable ASCII only, at most 4096 bytes on at most 40 lines. Join steps with `;`
  only when they are all needed for the one answer.
- **Minimal time.** `--minutes` as short as the command needs (default 5; the target caps it).
- **Honest reason.** `--why` says what you will learn or do, in words the approver can judge at a
  glance: 1 to 500 visible characters, shown on the phone exactly as you send it.
- **A thread link the broker accepts, or none.** The broker refuses any `--thread` that is not an
  `https://` link, and a refused request never reaches the approver. Pass the PR, issue or other
  https page this work belongs to, if there is one and it holds no secret; otherwise leave
  `--thread` out. Never make a link up.
  - The exact `t3-thread://v2/<environment UUID>/<thread id>` link of the T3 thread that started
    this work is better, but only once the approver, or this skill, says the broker accepts it.
    Take it as T3 gives it; never assemble one from IDs. A vouch CLI that lists `t3-thread://` in
    its help does not mean the broker you reach accepts it.
- **Run it in the foreground with a long enough timeout.** `vouch` waits up to 2 minutes for the
  approval, then for the command. Give your shell tool a timeout of at least 5 minutes (300000 ms),
  or it kills the request while the approver is deciding. Do not run it in the background.
- `VOUCH_URL` is set for you. If `vouch` is missing or says the broker URL is unset, this machine
  is not set up for vouch: stop and say so.

## Leaving a line for your coordinator

When you cannot reach your coordinator's thread (no T3 link back to it) and the work cannot go on
without telling it something, leave it one line:

```sh
coord inbox send --target <target> --to <thread id> \
  --link "https://github.com/<owner>/<repo>/pull/<n>" '<line>'
```

- `--target` and `--to` are the exact vouch target alias and thread id your coordinator gave you
  for this. Without both, you cannot use this. Never guess either, build one from IDs, or take one
  from shared state (`coord status`, an initiative record, another thread).
- The line is one line of printable ASCII, at most 400 characters. Say what you need or found,
  plainly; no secrets. `--link` is optional and follows the thread-link rule above.
- `send` prints the exact `vouch ssh <target> --minutes 2 ...` command it will run, then runs it
  once, so the approver approves it on their phone like any other request and sees the thread and
  the line. `--dry-run` prints the command and sends nothing.
- Run it in the foreground with a timeout of at least 5 minutes (300000 ms), as above.
- `received: inbox <id> ...` means the line is stored in a private spool on the coordinator's
  machine, not that anyone has read it. That machine's coord reconciler then sends it to the
  addressed thread as a message, the same way it tells a coordinator that a worker handed back a
  PR, and that wakes the thread even when it is idle. The line waits for a later pass while the
  thread is asking the approver a question (a message then would answer it), while the thread is
  archived or missing, and when T3 fails; it is deleted only once sent. Nothing more is yours to
  do: no ack, no second line to check on it. The line is never the approver's approval of
  anything. Do not wait for an answer through it.
- Any other result means the line was not stored. `send` never retries and neither do you: no
  second `send`, reworded or not, to the same or another thread or target, and never another route
  (a hand-built `vouch ssh`, ssh, another agent or machine). Stop and say so in your own thread.
  Exit `1` means the target host refused it and stored nothing (it does not receive lines for
  that alias, or that thread is not live there); `2` means an argument was refused before anything
  was asked; vouch's codes below mean the same as for any request.

## What the result means

| Exit | Meaning | What you do |
|---|---|---|
| the command's own | it ran | use the output |
| 77 | denied | stop. Do not ask again for this, reworded or not. Tell the approver what you needed and wait |
| 75 | nobody approved within 2 minutes | stop. Do not ask again on your own. Tell the approver, and ask again only if they say so |
| 70 | the broker refused or something failed | stop and report the message. Do not send the request again, changed or not (dropping or swapping `--thread` included) |
| 64 | bad usage | fix the call once |
| 255 | ssh failed, or the time ran out | report it. Ask again only if the command never ran and the approver agrees |

## Never

- Never reach the machine any other way: no direct `ssh`, Tailscale SSH, `tailscale` commands,
  stored keys, or another agent or machine asking for you.
- Never ask twice for the same thing. One request, one answer. Each prompt interrupts the approver.
- Never change the command after approval, or hide work in it (downloads, scripts written to
  `/tmp`, encoded payloads). The approval covers exactly what the approver saw.
- Never put secrets in the command, the reason, the line or the thread link.
