---
name: vouch-access
description: Ask Jamie to approve running one command on TKOL (his Mac) through vouch, with phone approval, including `coord inbox send` to leave one line for your coordinator's TKOL thread when you have no T3 link back. Use only when a task cannot finish without it, and never to get around a denial, a timeout or a missing approval.
---

# Asking for access to TKOL with vouch

`vouch ssh tkol` asks Jamie, on his phone, to let this machine run **one command** on TKOL as
**his own account, `jkp`**. He sees the exact command, your reason and your thread link, and
approves with Face ID. On approval `vouch` runs the command once through the broker (vouchd, the
service that asks for approval and carries the connection to TKOL) and exits with its exit code.
Nothing else changes hands: no shell, no key you keep, no second command. One approval runs one
command once; a connection that drops needs a new approval.

`tkol` is the only target. Never name another alias or account; how the broker reaches `jkp` is
not yours to use.

Running as `jkp` means the command can read, change and delete Jamie's files and use his keys and
logins, and what it changes stays changed. That is why the rules below are strict.

## When to ask

Ask only when all of these hold:

- the task needs something that exists only on TKOL (a log, a process list, a launchd job's state);
- you cannot get it another way: a repo, a PR, CI, the coordination store (`coord status`), a status page, or asking Jamie in the thread;
- one non-interactive command answers it.

Do not ask for convenience, for exploration, or "in case". If the fix belongs in configuration
(dotfiles, Ansible), find the cause with the smallest read-only command, then change the
configuration through a PR. Never fix TKOL's state through vouch unless Jamie asked for exactly that.

## How to ask

```sh
vouch ssh tkol --minutes 2 --why "<one plain sentence: what you need and why>" \
  --thread "https://github.com/<owner>/<repo>/pull/<n>" -- '<one command>'
```

With no safe https link to give, leave `--thread` out:

```sh
vouch ssh tkol --minutes 2 --why "<one plain sentence: what you need and why>" -- '<one command>'
```

- **Minimal command.** The smallest read-only command that answers the question. Put it in one
  quoted string; it runs under `/bin/sh -c` as `jkp` in his home directory, with a clean
  environment (`PATH=/usr/bin:/bin:/usr/sbin:/sbin`, no login shell or startup files), no input,
  no terminal and no sudo. Name anything outside that `PATH` by its full path. Printable ASCII
  only, at most 4096 bytes on at most 40 lines. Join steps with `;` only when they are all needed
  for the one answer.
- **Minimal time.** `--minutes` as short as the command needs (default 5; TKOL caps it).
- **Honest reason.** `--why` says what you will learn or do, in words Jamie can judge at a glance.
- **A thread link the broker accepts, or none.** The broker refuses any `--thread` that is not an
  `https://` link, and a refused request never reaches Jamie. Pass the PR, issue or other https
  page this work belongs to, if there is one and it holds no secret; otherwise leave `--thread`
  out. Never make a link up.
  - The exact `t3-thread://v2/<environment UUID>/<thread id>` link of the T3 thread that started
    this work is better, but only once Jamie, or this skill, says the broker accepts it. Take it
    as T3 gives it; never assemble one from IDs. The vouch CLI's version says nothing about what
    the broker accepts.
- **Run it in the foreground with a long enough timeout.** `vouch` waits up to 2 minutes for the
  approval, then for the command. Give your shell tool a timeout of at least 5 minutes (300000 ms),
  or it kills the request while Jamie is approving it. Do not run it in the background.
- `VOUCH_URL` is set for you. If `vouch` is missing or says the broker URL is unset, this machine
  is not set up for vouch: stop and say so.

## Leaving a line for your coordinator

When you cannot reach your coordinator's thread (no T3 link back to it) and the work cannot go on
without telling it something, leave one line for that thread on TKOL:

```sh
coord inbox send --to <thread id> --link "https://github.com/<owner>/<repo>/pull/<n>" '<line>'
```

- `--to` is the exact TKOL thread id your coordinator gave you for this. With none given, you
  cannot use this. Never guess one, build one from IDs, or take one from shared state (`coord
  status`, an initiative record, another thread).
- The line is one line of printable ASCII, at most 400 characters. Say what you need or found,
  plainly; no secrets. `--link` is optional and follows the thread-link rule above.
- `send` prints the exact `vouch ssh tkol --minutes 2 ...` command it will run, then runs it once,
  so Jamie approves it on his phone like any other request and sees the thread and the line.
  `--dry-run` prints the command and sends nothing.
- Run it in the foreground with a timeout of at least 5 minutes (300000 ms), as above.
- `received: inbox <id> ...` means the line is stored in a private spool on TKOL. That is all.
  The coordinator's thread sees it when it next ends a turn, and keeps seeing it until it runs
  `coord inbox ack <id>`. Nothing wakes an idle thread, and the line is never Jamie's approval of
  anything. Do not wait for an answer through it.
- Any other result means the line was not stored. `send` never retries and neither do you: no
  second `send`, reworded or not, to the same or another thread, and never another route (a
  hand-built `vouch ssh`, ssh, another agent or machine). Stop and tell Jamie in your own thread.
  Exit `1` means TKOL could not find that thread live; `2` means the thread id, line or link was
  refused before anything was asked; vouch's codes below mean the same as for any request.

## What the result means

| Exit | Meaning | What you do |
|---|---|---|
| the command's own | it ran | use the output |
| 77 | denied | stop. Do not ask again for this, reworded or not. Tell Jamie what you needed and wait |
| 75 | nobody approved within 2 minutes | stop. Do not ask again on your own. Tell Jamie, and ask again only if he says so |
| 70 | the broker refused or something failed | stop and report the message. Do not send the request again, changed or not (dropping or swapping `--thread` included) |
| 64 | bad usage | fix the call once |
| 255 | ssh failed, or the time ran out | report it. Ask again only if the command never ran and Jamie agrees |

## Never

- Never reach TKOL any other way: no direct `ssh`, Tailscale SSH, `tailscale` commands, stored
  keys, or another agent or machine asking for you.
- Never ask twice for the same thing. One request, one answer. Each prompt interrupts Jamie.
- Never change the command after approval, or hide work in it (downloads, scripts written to
  `/tmp`, encoded payloads). The approval covers exactly what he saw.
- Never put secrets in the command, the reason, the line or the thread link.
