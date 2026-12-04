#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$root/dot_local/bin/executable_backup-exclusions" <<'PY'
import fcntl
import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import runpy
import time
import threading
from unittest.mock import patch

with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp).resolve()
    checkout = root / 'checkout with spaces'
    checkout.mkdir()
    (checkout / '.git').touch()
    bin_dir = root / 'bin'
    bin_dir.mkdir()
    for name, body in {
        'gtimeout': 'shift 4; exec \"$@\"',
        'asimov': 'printf "%s\\n" "$*" >> "$XDG_STATE_HOME/calls"\n[ ! -f "$XDG_STATE_HOME/fail" ]',
    }.items():
        tool = bin_dir / name
        tool.write_text('#!/bin/sh\n' + body + '\n')
        tool.chmod(0o755)
    # A verity dev shell exports its worktree supervisor's state dir.
    # The wake-up runs mise by its fixed path, never whatever pitchfork is on PATH.
    kick_home = root / 'kick-home'
    (kick_home / '.local/bin').mkdir(parents=True)
    mise = kick_home / '.local/bin/mise'
    mise.write_text('#!/bin/sh\nprintf "%s %s %s %s\\n" "$PWD" "${PITCHFORK_CONFIG_DIR:-}" "${PITCHFORK_STATE_DIR:-unset}" "$*" >> "$XDG_STATE_HOME/kicks"\n')
    mise.chmod(0o755)
    env = dict(os.environ, XDG_STATE_HOME=tmp, HOME=str(kick_home), PATH=f'{bin_dir}:/usr/bin:/bin', PITCHFORK_STATE_DIR=tmp + '/verity-sup')
    def run(*args):
        return subprocess.run([sys.executable, sys.argv[1], *map(str, args)], env=env,
                              capture_output=True, text=True, timeout=30)
    result = run(checkout)
    assert result.returncode == 0, result.stderr
    result = run(checkout)
    assert result.returncode == 0, result.stderr
    db = sqlite3.connect(root / 'backup-exclusions/queue.sqlite3')
    assert db.execute('select count(*) from jobs').fetchone()[0] == 1
    # Each enqueue wakes the worker through the job supervisor, never verity's.
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and len((root / 'kicks').read_text().splitlines() if (root / 'kicks').exists() else []) < 2:
        time.sleep(0.1)
    kick = f'/ {kick_home}/.config/pitchfork-jobs unset x -- pitchfork start backup-exclusions'
    assert (root / 'kicks').read_text().splitlines() == [kick, kick], (root / 'kicks').read_text()
    with (root / 'backup-exclusions/worker.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert run('--run').returncode == 0
        assert not (root / 'calls').exists()
    (root / 'fail').touch()
    failed = run('--run')
    assert failed.returncode != 0
    assert db.execute('select count(*) from jobs').fetchone()[0] == 1
    (root / 'fail').unlink()
    assert run('--run').returncode == 0
    assert db.execute('select count(*) from jobs').fetchone()[0] == 0
    assert '--no-cache ' + str(checkout) in (root / 'calls').read_text()
    result = run(checkout)
    assert result.returncode == 0, result.stderr
    (checkout / '.git').unlink()
    before = (root / 'calls').read_text()
    assert run('--run').returncode == 0
    assert (root / 'calls').read_text() == before
    assert db.execute('select count(*) from jobs').fetchone()[0] == 0
    worker = runpy.run_path(sys.argv[1])
    home = root / 'home'
    work = home / 'Work'
    work.mkdir(parents=True)
    with patch.dict(os.environ, env), patch.object(sys, 'argv', ['worker', '--run']), \
         patch.object(pathlib.Path, 'home', return_value=home):
        for hour, expected in [(12, 0), (3, 1), (3, 0)]:
            now = time.mktime((2026, 11, 18, hour, 0, 0, 0, 0, -1))
            before = len((root / 'calls').read_text().splitlines())
            with patch.object(time, 'time', return_value=now):
                assert worker['main']() == 0
            calls = (root / 'calls').read_text().splitlines()[before:]
            assert len(calls) == expected
            if calls:
                assert str(work) in calls[0]
    dependency = checkout / 'node_modules'
    dependency.mkdir()
    venv = checkout / '.venv'
    venv.mkdir()
    assert run(dependency, venv).returncode == 0
    before = (root / 'calls').read_text()
    with patch.dict(os.environ, env), patch.object(sys, 'argv', ['worker', '--run']), \
         patch.dict(worker['main'].__globals__, exclude=lambda path: True):
        assert worker['main']() == 0
    assert db.execute('select count(*) from jobs').fetchone()[0] == 0
    assert (root / 'calls').read_text() == before
    (checkout / '.git').touch()
    cache = checkout / '.moon/cache'
    cache.mkdir(parents=True)
    assert run(checkout, dependency, venv).returncode == 0
    excluded = []
    with patch.dict(os.environ, env), patch.object(sys, 'argv', ['worker', '--run']), \
         patch.dict(worker['main'].__globals__, exclude=lambda path: excluded.append(path) or True):
        assert worker['main']() == 0
    assert set(excluded) == {dependency, venv, cache}
    assert (root / 'calls').read_text() == before
    (checkout / '.git').unlink()
    assert run(checkout).returncode != 0
    link = checkout / 'other' / '.venv'
    link.parent.mkdir()
    link.symlink_to(dependency, target_is_directory=True)
    assert run(link).returncode != 0
    marked = threading.Event()
    def scanning(_root):
        with sqlite3.connect(root / 'backup-exclusions/queue.sqlite3') as writer:
            writer.execute('insert into jobs values (?, ?)', (str(dependency), 'during-sweep'))
        assert marked.wait(10), 'full scan blocked the exclusion queue'
        return True
    with patch.dict(os.environ, env), patch.object(sys, 'argv', ['worker', '--run']), \
         patch.object(pathlib.Path, 'home', return_value=home), \
         patch.object(time, 'time', return_value=time.mktime((2026, 11, 19, 3, 0, 0, 0, 0, -1))), \
         patch.dict(worker['main'].__globals__, scan=scanning, exclude=lambda path: marked.set() or True):
        assert worker['main']() == 0
    assert db.execute('select count(*) from jobs').fetchone()[0] == 0
    warning = f'! {root / "vanished"}: read-only, cannot be excluded — skipping.\n'
    with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, stderr=warning)):
        assert worker['scan'](str(work))
    (root / 'vanished').mkdir()
    with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, stderr=warning)):
        from contextlib import redirect_stderr, redirect_stdout
        from io import StringIO
        with redirect_stderr(StringIO()) as errors, redirect_stdout(StringIO()):
            assert not worker['scan'](str(work))
        assert warning in errors.getvalue()
    repo, linked = work / 'project', root / 'linked project'
    def git(*args):
        subprocess.run(['git', '-c', 'core.hooksPath=/dev/null', *map(str, args)], check=True,
                       capture_output=True, env={k: v for k, v in env.items() if not k.startswith('GIT_')})
    git('init', repo)
    (repo / '.gitignore').write_text('output-*\n')
    (repo / '.backup-exclusions').write_text('output-*\n../output-outside\n')
    git('-C', repo, 'add', '.gitignore', '.backup-exclusions')
    (repo / 'output-tracked').mkdir()
    (repo / 'output-tracked/keep').touch()
    git('-C', repo, 'add', '-f', 'output-tracked/keep')
    git('-C', repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
        'commit', '-qm', 'fixture')
    git('-C', repo, 'worktree', 'add', '--detach', linked)
    (repo / 'output-cache').mkdir()
    (linked / 'output-cache').mkdir()
    (linked / 'output-link').symlink_to(repo / 'output-cache')
    (work / 'output-outside').mkdir()
    config = home / '.config/backup-exclusions'
    config.mkdir(parents=True)
    (config / 'repos').write_text(str(repo) + '\n')
    scanned, marked = [], []
    with patch.dict(os.environ, env, clear=True), patch.object(pathlib.Path, 'home', return_value=home), \
         patch.dict(worker['main'].__globals__,
                    scan=lambda path: scanned.append(pathlib.Path(path)) or True,
                    exclude=lambda path, **_: marked.append(path) or True):
        assert all(worker['full_scan'](worker['registered_checkouts']()))
    assert scanned == [work, linked], scanned
    assert set(marked) == {repo / 'output-cache', linked / 'output-cache'}, marked
print('backup-exclusions: PASS (deduplicate, single owner, retry, scoped scan, retired checkout)')
PY
