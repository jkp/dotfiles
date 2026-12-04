#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.8"
# ///

import json
import os
import re
import subprocess
import sys
from pathlib import Path

PROTECTED_BRANCHES = {'main', 'master'}

# Git global options (before subcommand) that consume the following token as a value.
GIT_GLOBAL_VALUE_FLAGS = {
    '-c',
    '--namespace',
    '--super-prefix',
    '--config-env',
    '--attr-source',
}

# `git push` options that consume the following token as a value (when not using `=`).
GIT_PUSH_VALUE_FLAGS = {
    '--repo',
    '--receive-pack',
    '--exec',
    '-o',
    '--push-option',
    '--recurse-submodules',
}

ENV_ASSIGN_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=(.*)$', re.DOTALL)
SHELL_KEYWORDS = {'{', '}', 'then', 'do', 'else', 'elif', '!', 'if', 'while', 'until'}
SIMPLE_WRAPPERS = {'command', 'builtin', 'time', 'nohup', 'exec'}
_UNSET = object()


def _run_git(args, cwd=None, git_dir=None, work_tree=None):
    """Run a git command against the target directory/repo and return stripped stdout, or None."""
    if cwd is None and git_dir is None:
        return None
    cmd = ['git']
    if cwd is not None:
        if not cwd.exists():
            return None
        cmd.extend(['-C', str(cwd)])
    if git_dir is not None:
        cmd.extend(['--git-dir', str(git_dir)])
    if work_tree is not None:
        cmd.extend(['--work-tree', str(work_tree)])
    cmd.extend(args)
    try:
        result = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            check=True,
        )
        return result.stdout.strip()
    except (subprocess.SubprocessError, OSError):
        return None


def find_git_root(cwd=None, git_dir=None, work_tree=None):
    """
    Find the git repository root directory for the target working directory.

    Returns:
        Path | None: The git repo top-level directory, or None if not in a git repo / unresolved.
    """
    if cwd is None and git_dir is None:
        return None
    out = _run_git(['rev-parse', '--show-toplevel'], cwd=cwd, git_dir=git_dir, work_tree=work_tree)
    return Path(out) if out else None


def get_current_branch(cwd=None, git_dir=None, work_tree=None):
    """Get the current git branch name for the target directory, or None if unavailable."""
    if cwd is None and git_dir is None:
        return None
    return _run_git(['rev-parse', '--abbrev-ref', 'HEAD'], cwd=cwd, git_dir=git_dir, work_tree=work_tree)


def has_no_verify_flag(command):
    """
    Check if a command contains the --no-verify flag.

    Args:
        command: The command string to check

    Returns:
        bool: True if the command contains --no-verify, False otherwise
    """
    normalized = ' '.join(command.split())
    return '--no-verify' in normalized


def _consume_cmd_subst(command, idx):
    """Consume `$( ... )` starting at `idx` (pointing at `$`), returning `(text, next_idx)`."""
    n = len(command)
    out = ['$']
    idx += 1
    if idx >= n or command[idx] != '(':
        return ''.join(out), idx
    out.append('(')
    idx += 1
    depth = 1
    quote = None
    while idx < n and depth > 0:
        ch = command[idx]
        if quote == "'":
            out.append(ch)
            if ch == "'":
                quote = None
            idx += 1
            continue
        if quote == '"':
            if ch == '\\' and idx + 1 < n:
                out.append(ch)
                out.append(command[idx + 1])
                idx += 2
                continue
            out.append(ch)
            if ch == '"':
                quote = None
            idx += 1
            continue
        if ch == '\\' and idx + 1 < n:
            out.append(ch)
            out.append(command[idx + 1])
            idx += 2
            continue
        if ch in ("'", '"'):
            quote = ch
            out.append(ch)
            idx += 1
            continue
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
        out.append(ch)
        idx += 1
    return ''.join(out), idx


def tokenize_shell(command):
    """
    Tokenize a shell command into operators and word tuples without raising on malformed syntax.

    Returns a list of:
        ('OP', op_str)
        ('WORD', text, has_expansion, unquoted_leading_tilde, is_redirection)
    """
    tokens = []
    n = len(command)
    i = 0

    while i < n:
        ch = command[i]

        # Skip horizontal whitespace
        if ch in (' ', '\t', '\r'):
            i += 1
            continue

        # Line continuation outside a word
        if ch == '\\' and i + 1 < n and command[i + 1] == '\n':
            i += 2
            continue

        # Comment to end of line
        if ch == '#':
            while i < n and command[i] != '\n':
                i += 1
            continue

        # Newline operator
        if ch == '\n':
            tokens.append(('OP', '\n'))
            i += 1
            continue

        # Control operators (excluding &>/&>> redirections)
        if command[i:i + 2] in ('&&', '||', ';;'):
            tokens.append(('OP', command[i:i + 2]))
            i += 2
            continue
        if ch in (';', '|', '(', ')'):
            tokens.append(('OP', ch))
            i += 1
            continue
        if ch == '&' and command[i:i + 2] != '&>':
            tokens.append(('OP', '&'))
            i += 1
            continue

        # Parse a word
        buf = []
        has_expansion = False
        unquoted_leading_tilde = (ch == '~')
        unquoted_redir_start = False
        quote = None
        started = False

        # Detect unquoted redirection prefix: >, <, &>, or <digits>> / <digits><
        if ch in ('>', '<') or command[i:i + 2] == '&>':
            unquoted_redir_start = True
        elif ch.isdigit():
            j = i
            while j < n and command[j].isdigit():
                j += 1
            if j < n and command[j] in ('>', '<'):
                unquoted_redir_start = True

        while i < n:
            ch = command[i]

            if quote == "'":
                if ch == "'":
                    quote = None
                else:
                    buf.append(ch)
                i += 1
                continue

            if quote == '"':
                if ch == '"':
                    quote = None
                    i += 1
                    continue
                if ch == '\\' and i + 1 < n:
                    nxt = command[i + 1]
                    if nxt == '\n':
                        i += 2
                        continue
                    if nxt in ('"', '\\', '$', '`'):
                        buf.append(nxt)
                        i += 2
                        continue
                    buf.append('\\')
                    buf.append(nxt)
                    i += 2
                    continue
                if ch == '$':
                    has_expansion = True
                    if i + 1 < n and command[i + 1] == '(':
                        sub, i = _consume_cmd_subst(command, i)
                        buf.append(sub)
                        continue
                    buf.append(ch)
                    i += 1
                    continue
                if ch == '`':
                    has_expansion = True
                    buf.append(ch)
                    i += 1
                    while i < n:
                        c2 = command[i]
                        if c2 == '\\' and i + 1 < n:
                            buf.append(c2)
                            buf.append(command[i + 1])
                            i += 2
                            continue
                        buf.append(c2)
                        i += 1
                        if c2 == '`':
                            break
                    continue
                buf.append(ch)
                i += 1
                continue

            # Unquoted state
            if ch in (' ', '\t', '\r', '\n', ';', '|', '(', ')'):
                break
            if ch in ('>', '<') and started and not unquoted_redir_start:
                break
            if ch == '&':
                # Allow >&, <&, and &> inside redirections (e.g. 2>&1, &>/dev/null)
                prev = buf[-1] if buf else ''
                if prev in ('>', '<') or (not started and command[i:i + 2] == '&>'):
                    buf.append(ch)
                    started = True
                    i += 1
                    continue
                break

            started = True
            if ch in ("'", '"'):
                quote = ch
                i += 1
                continue
            if ch == '\\' and i + 1 < n:
                nxt = command[i + 1]
                if nxt == '\n':
                    i += 2
                    continue
                buf.append(nxt)
                i += 2
                continue
            if ch == '$':
                has_expansion = True
                if i + 1 < n and command[i + 1] == '(':
                    sub, i = _consume_cmd_subst(command, i)
                    buf.append(sub)
                    continue
                buf.append(ch)
                i += 1
                continue
            if ch == '`':
                has_expansion = True
                buf.append(ch)
                i += 1
                while i < n:
                    c2 = command[i]
                    if c2 == '\\' and i + 1 < n:
                        buf.append(c2)
                        buf.append(command[i + 1])
                        i += 2
                        continue
                    buf.append(c2)
                    i += 1
                    if c2 == '`':
                        break
                continue
            buf.append(ch)
            i += 1

        tokens.append(('WORD', ''.join(buf), has_expansion, unquoted_leading_tilde, unquoted_redir_start))

    return tokens


def _strip_redirections(words):
    """Remove shell redirection tokens (and their filename arguments) from a word list."""
    standalone_redir = re.compile(r'^(?:\d+)?(?:>>?|<<?|[<>]&|&>>?|<>|<<<)$')
    cleaned = []
    i = 0
    while i < len(words):
        text, _exp, _tilde, is_redir = words[i]
        if is_redir:
            if standalone_redir.match(text):
                i += 2  # skip operator + target word
            else:
                i += 1  # skip attached redirection like 2>&1 or >/dev/null
            continue
        cleaned.append(words[i])
        i += 1
    return cleaned


def _resolve_path(current_cwd, path_text, has_expansion, unquoted_leading_tilde):
    """
    Resolve a target directory path relative to current_cwd.

    Returns:
        Path | None: Resolved Path, or None if the path cannot be resolved statically
                     (e.g. contains shell variable expansion or relative to an unresolved cwd).
    """
    if has_expansion:
        return None
    if path_text == '':
        return current_cwd
    if unquoted_leading_tilde and path_text.startswith('~'):
        expanded = os.path.expanduser(path_text)
        # If ~user couldn't be expanded, treat as unresolved rather than relative
        if expanded.startswith('~'):
            return None
        return Path(os.path.normpath(expanded))
    p = Path(path_text)
    if p.is_absolute():
        return Path(os.path.normpath(str(p)))
    if current_cwd is None:
        return None
    return Path(os.path.normpath(os.path.join(str(current_cwd), path_text)))


def _normalize_branch_ref(ref):
    ref = ref.lstrip('+')
    if ref.startswith('refs/heads/'):
        return ref[len('refs/heads/'):]
    return ref


def _classify_refspec(refspec, has_expansion):
    """
    Classify a git push refspec as:
        'protected'      - explicitly targets main or master (e.g. main, HEAD:main, refs/heads/main)
        'current_branch' - pushes current branch (HEAD, @, HEAD:HEAD)
        'unknown'        - contains shell expansion in the destination
        'safe'           - explicitly targets a non-protected branch/ref
    """
    rs = refspec.lstrip('+')
    if ':' in rs:
        _src, dst = rs.split(':', 1)
        dst_norm = _normalize_branch_ref(dst)
        if dst_norm in PROTECTED_BRANCHES:
            return 'protected'
        if dst_norm in ('HEAD', '@'):
            return 'current_branch'
        if has_expansion and ('$' in dst or '`' in dst):
            return 'unknown'
        return 'safe'

    norm = _normalize_branch_ref(rs)
    if norm in PROTECTED_BRANCHES:
        return 'protected'
    if norm in ('HEAD', '@'):
        return 'current_branch'
    if has_expansion:
        return 'unknown'
    return 'safe'


def _parse_git_push(words, current_cwd, env_git_dir=None, env_work_tree=None):
    """
    If `words` is a `git ... push ...` invocation, return a dict describing the push target:
        {
            'target_dir': Path | None,
            'git_dir': Path | None,
            'work_tree': Path | None,
            'unresolved': bool,
            'push_args': list[word_tuple],
        }
    Otherwise return None.
    """
    if not words:
        return None
    cmd_text, cmd_exp, _cmd_tilde, _cmd_redir = words[0]
    if cmd_exp or os.path.basename(cmd_text) != 'git':
        return None

    effective_dir = current_cwd
    has_git_dir = env_git_dir is not None
    git_dir = env_git_dir[0] if env_git_dir is not None else None
    git_dir_unresolved = (env_git_dir is not None and not env_git_dir[1])
    has_work_tree = env_work_tree is not None
    work_tree = env_work_tree[0] if env_work_tree is not None else None
    work_tree_unresolved = (env_work_tree is not None and not env_work_tree[1])

    i = 1
    subcommand = None
    while i < len(words):
        text, has_exp, tilde, _redir = words[i]

        if text == '-C':
            if i + 1 < len(words):
                ntext, nexp, ntilde, _nredir = words[i + 1]
                effective_dir = _resolve_path(effective_dir, ntext, nexp, ntilde)
                i += 2
                continue
            effective_dir = None
            i += 1
            continue

        if text.startswith('-C') and len(text) > 2:
            effective_dir = _resolve_path(effective_dir, text[2:], has_exp, False)
            i += 1
            continue

        if text == '--git-dir':
            has_git_dir = True
            if i + 1 < len(words):
                ntext, nexp, ntilde, _nredir = words[i + 1]
                git_dir = _resolve_path(effective_dir, ntext, nexp, ntilde)
                git_dir_unresolved = (git_dir is None)
                i += 2
                continue
            git_dir = None
            git_dir_unresolved = True
            i += 1
            continue

        if text.startswith('--git-dir='):
            has_git_dir = True
            val = text[len('--git-dir='):]
            git_dir = _resolve_path(effective_dir, val, has_exp, False)
            git_dir_unresolved = (git_dir is None)
            i += 1
            continue

        if text == '--work-tree':
            has_work_tree = True
            if i + 1 < len(words):
                ntext, nexp, ntilde, _nredir = words[i + 1]
                work_tree = _resolve_path(effective_dir, ntext, nexp, ntilde)
                work_tree_unresolved = (work_tree is None)
                i += 2
                continue
            work_tree = None
            work_tree_unresolved = True
            i += 1
            continue

        if text.startswith('--work-tree='):
            has_work_tree = True
            val = text[len('--work-tree='):]
            work_tree = _resolve_path(effective_dir, val, has_exp, False)
            work_tree_unresolved = (work_tree is None)
            i += 1
            continue

        if text in GIT_GLOBAL_VALUE_FLAGS:
            i += 2
            continue

        if text.startswith('-'):
            i += 1
            continue

        subcommand = text
        i += 1
        break

    if subcommand != 'push':
        return None

    unresolved = (effective_dir is None) or git_dir_unresolved or work_tree_unresolved
    return {
        'target_dir': effective_dir,
        'git_dir': git_dir if has_git_dir else None,
        'work_tree': work_tree if has_work_tree else None,
        'unresolved': unresolved,
        'push_args': words[i:],
    }


def _is_parsed_push_protected(push_info):
    """
    Check whether a parsed `git push` targets main or master.

    Two-layer check:
    1. Explicit protected target in refspecs (`main`, `master`, `HEAD:main`, `feat:main`,
       `refs/heads/main`, `:main`, `--all`, `--branches`, `--mirror`).
    2. Current branch check on the target repo if no explicit safe refspec is given
       (bare push, `git push origin`, `git push origin HEAD`, etc.).
    """
    push_args = push_info['push_args']
    has_repo_flag = False
    pushes_all = False
    positional = []

    i = 0
    end_of_opts = False
    while i < len(push_args):
        text, has_exp, _tilde, _redir = push_args[i]
        if not end_of_opts and text == '--':
            end_of_opts = True
            i += 1
            continue
        if not end_of_opts and text.startswith('-'):
            if text in ('--all', '--branches', '--mirror'):
                pushes_all = True
                i += 1
                continue
            if text == '--repo':
                has_repo_flag = True
                i += 2
                continue
            if text.startswith('--repo='):
                has_repo_flag = True
                i += 1
                continue
            if text in GIT_PUSH_VALUE_FLAGS:
                i += 2
                continue
            i += 1
            continue
        positional.append((text, has_exp))
        i += 1

    if pushes_all:
        return True

    if has_repo_flag:
        remote = None
        refspecs = positional
    elif len(positional) >= 2:
        remote = positional[0]
        refspecs = positional[1:]
    elif len(positional) == 1:
        remote = positional[0]
        refspecs = []
    else:
        remote = None
        refspecs = []

    # Layer 1: explicit protected branch / refspec
    needs_branch_check = False
    if refspecs:
        for rs_text, rs_exp in refspecs:
            kind = _classify_refspec(rs_text, rs_exp)
            if kind == 'protected':
                return True
            if kind in ('current_branch', 'unknown'):
                needs_branch_check = True
    else:
        # e.g. `git push main` (missing remote) or bare `git push` / `git push origin`
        if remote is not None and _normalize_branch_ref(remote[0]) in PROTECTED_BRANCHES:
            return True
        needs_branch_check = True

    if not needs_branch_check:
        return False

    # Layer 2: check target repo's current branch
    if push_info['unresolved']:
        # Fail safe: target directory cannot be resolved statically, and no explicit
        # non-protected refspec was given.
        return True

    branch = get_current_branch(
        cwd=push_info['target_dir'],
        git_dir=push_info['git_dir'],
        work_tree=push_info['work_tree'],
    )
    if branch in PROTECTED_BRANCHES:
        return True

    return False


def _strip_prefixes(words, current_cwd):
    """
    Strip leading shell keywords, env assignments, and command wrappers.

    Returns `(remaining_words, effective_cwd, env_git_dir, env_work_tree)` where
    `env_git_dir` and `env_work_tree` are either `None` (not set) or `(resolved_path, resolved_ok)`.
    """
    effective_cwd = current_cwd
    env_git_dir = None
    env_work_tree = None
    i = 0

    while i < len(words):
        text, has_exp, _tilde, _redir = words[i]

        if not has_exp and text in SHELL_KEYWORDS:
            i += 1
            continue

        m = ENV_ASSIGN_RE.match(text)
        if m:
            name, val = text.split('=', 1)
            if name == 'GIT_DIR':
                resolved = _resolve_path(effective_cwd, val, has_exp, False)
                env_git_dir = (resolved, resolved is not None)
            elif name == 'GIT_WORK_TREE':
                resolved = _resolve_path(effective_cwd, val, has_exp, False)
                env_work_tree = (resolved, resolved is not None)
            i += 1
            continue

        if not has_exp and text in SIMPLE_WRAPPERS:
            i += 1
            if text == 'command':
                while i < len(words) and words[i][0] in ('-p', '-v', '-V', '--'):
                    flag = words[i][0]
                    i += 1
                    if flag == '--':
                        break
            continue

        if not has_exp and text == 'env':
            i += 1
            while i < len(words):
                t, he, _ti, _re = words[i]
                if t == '--':
                    i += 1
                    break
                if t in ('-u', '--unset'):
                    i += 2
                    continue
                if t in ('-C', '--chdir'):
                    if i + 1 < len(words):
                        nt, nhe, nti, _nre = words[i + 1]
                        effective_cwd = _resolve_path(effective_cwd, nt, nhe, nti)
                        i += 2
                        continue
                    effective_cwd = None
                    i += 1
                    continue
                if t.startswith('--chdir='):
                    effective_cwd = _resolve_path(effective_cwd, t[len('--chdir='):], he, False)
                    i += 1
                    continue
                if t.startswith('-'):
                    i += 1
                    continue
                if ENV_ASSIGN_RE.match(t):
                    name, val = t.split('=', 1)
                    if name == 'GIT_DIR':
                        resolved = _resolve_path(effective_cwd, val, he, False)
                        env_git_dir = (resolved, resolved is not None)
                    elif name == 'GIT_WORK_TREE':
                        resolved = _resolve_path(effective_cwd, val, he, False)
                        env_work_tree = (resolved, resolved is not None)
                    i += 1
                    continue
                break
            continue

        if not has_exp and text == 'nice':
            i += 1
            if i < len(words) and words[i][0] == '-n':
                i += 2
            elif i < len(words) and words[i][0].startswith('-'):
                i += 1
            continue

        if not has_exp and text == 'sudo':
            i += 1
            while i < len(words) and words[i][0].startswith('-'):
                flag = words[i][0]
                if flag == '--':
                    i += 1
                    break
                if flag in ('-u', '-g', '-C', '-D', '-h', '-p', '-r', '-t', '-U'):
                    i += 2
                else:
                    i += 1
            continue

        break

    # Strip trailing standalone `}`
    end = len(words)
    while end > i and not words[end - 1][1] and words[end - 1][0] == '}':
        end -= 1

    return words[i:end], effective_cwd, env_git_dir, env_work_tree


def _apply_cd(args, cwd, oldpwd):
    """Apply a `cd` command to `(cwd, oldpwd)` and return updated `(cwd, oldpwd)`."""
    i = 0
    while i < len(args):
        t = args[i][0]
        if t == '--':
            i += 1
            break
        if t in ('-L', '-P', '-e', '-@'):
            i += 1
            continue
        break

    if i >= len(args):
        return Path.home(), cwd

    target_text, has_exp, tilde, _redir = args[i]
    if target_text == '-' and not has_exp:
        return oldpwd, cwd
    if target_text == '' and not has_exp:
        return cwd, oldpwd

    new_cwd = _resolve_path(cwd, target_text, has_exp, tilde)
    return new_cwd, cwd


def _apply_pushd(args, cwd, oldpwd, dirstack):
    """Apply a `pushd` command to `(cwd, oldpwd, dirstack)`."""
    no_cd = False
    i = 0
    while i < len(args):
        t = args[i][0]
        if t == '--':
            i += 1
            break
        if t == '-n':
            no_cd = True
            i += 1
            continue
        break

    if i >= len(args):
        if dirstack:
            top = dirstack.pop()
            dirstack.append(cwd)
            return top, cwd, dirstack
        return None, cwd, dirstack

    target_text, has_exp, tilde, _redir = args[i]
    new_dir = _resolve_path(cwd, target_text, has_exp, tilde)
    if no_cd:
        dirstack.append(new_dir)
        return cwd, oldpwd, dirstack
    dirstack.append(cwd)
    return new_dir, cwd, dirstack


def _extract_shell_c_script(words):
    """If `words` is `sh|bash|zsh|fish ... -c <script>`, return `<script>` if static, else None."""
    if not words:
        return None
    cmd_text, cmd_exp, _t, _r = words[0]
    if cmd_exp or os.path.basename(cmd_text) not in ('sh', 'bash', 'zsh', 'fish'):
        return None

    i = 1
    while i < len(words):
        text, has_exp, _t, _r = words[i]
        if has_exp:
            return None
        if text == '--':
            return None
        if text == '-c' or (text.startswith('-') and not text.startswith('--') and 'c' in text[1:]):
            if i + 1 < len(words) and not words[i + 1][1]:
                return words[i + 1][0]
            return None
        if text.startswith('-'):
            i += 1
            continue
        return None
    return None


def is_push_to_protected_branch(command, base_cwd=_UNSET):
    """
    Check if a single command or compound shell command pushes to main/master
    in a target repo (without checking `.claude-allow-main-push`).
    """
    return _inspect_command_pushes(command, base_cwd=base_cwd, respect_opt_out=False)


def check_protected_push(command, base_cwd=_UNSET):
    """
    Return True if ANY `git push` in `command` targets main/master in a repo
    that does NOT have `.claude-allow-main-push` at its verified repo root.
    """
    return _inspect_command_pushes(command, base_cwd=base_cwd, respect_opt_out=True)


def _inspect_command_pushes(command, base_cwd=_UNSET, respect_opt_out=True, _depth=0):
    if _depth > 5:
        return False

    if base_cwd is _UNSET:
        cwd = Path.cwd()
    elif base_cwd is None:
        cwd = None
    else:
        cwd = Path(base_cwd)
    oldpwd = None
    dirstack = []
    subshell_stack = []

    tokens = tokenize_shell(command)
    current_words = []
    after_pipe = False

    def process_segment(words, in_pipeline):
        nonlocal cwd, oldpwd, dirstack
        cleaned = _strip_redirections(words)
        cleaned, seg_cwd, env_git_dir, env_work_tree = _strip_prefixes(cleaned, cwd)
        if not cleaned:
            return False

        cmd_text, cmd_exp, _t, _r = cleaned[0]

        if not cmd_exp and cmd_text == 'cd':
            if not in_pipeline:
                cwd, oldpwd = _apply_cd(cleaned[1:], cwd, oldpwd)
            return False

        if not cmd_exp and cmd_text == 'pushd':
            if not in_pipeline:
                cwd, oldpwd, dirstack = _apply_pushd(cleaned[1:], cwd, oldpwd, dirstack)
            return False

        if not cmd_exp and cmd_text == 'popd':
            if not in_pipeline:
                if dirstack:
                    oldpwd = cwd
                    cwd = dirstack.pop()
                else:
                    cwd = None
            return False

        nested = _extract_shell_c_script(cleaned)
        if nested is not None:
            if _inspect_command_pushes(nested, base_cwd=seg_cwd, respect_opt_out=respect_opt_out, _depth=_depth + 1):
                return True

        push_info = _parse_git_push(cleaned, seg_cwd, env_git_dir=env_git_dir, env_work_tree=env_work_tree)
        if push_info is None:
            return False

        if respect_opt_out and not push_info['unresolved']:
            git_root = find_git_root(
                cwd=push_info['target_dir'],
                git_dir=push_info['git_dir'],
                work_tree=push_info['work_tree'],
            )
            if git_root is not None and (git_root / '.claude-allow-main-push').exists():
                return False

        return _is_parsed_push_protected(push_info)

    for tok in tokens:
        if tok[0] == 'WORD':
            current_words.append(tok[1:])
            continue

        op = tok[1]
        in_pipeline = after_pipe or (op == '|')
        if current_words:
            if process_segment(current_words, in_pipeline):
                return True
            current_words = []

        if op == '(':
            subshell_stack.append((cwd, oldpwd, list(dirstack)))
            after_pipe = False
        elif op == ')':
            if subshell_stack:
                cwd, oldpwd, dirstack = subshell_stack.pop()
            after_pipe = False
        elif op == '|':
            after_pipe = True
        else:
            after_pipe = False

    if current_words:
        if process_segment(current_words, after_pipe):
            return True

    return False


def is_env_file_access(tool_name, tool_input):
    """
    Check if any tool is trying to access .env files containing sensitive data.
    """
    if tool_name in ['Read', 'Edit', 'MultiEdit', 'Write', 'Bash']:
        # Check file paths for file-based tools
        if tool_name in ['Read', 'Edit', 'MultiEdit', 'Write']:
            file_path = tool_input.get('file_path', '')
            if '.env' in file_path and not file_path.endswith('.env.sample'):
                return True

        # Check bash commands for .env file access
        elif tool_name == 'Bash':
            command = tool_input.get('command', '')
            # Pattern to detect .env file access (but allow .env.sample)
            env_patterns = [
                r'\b\.env\b(?!\.sample)',  # .env but not .env.sample
                r'cat\s+.*\.env\b(?!\.sample)',  # cat .env
                r'echo\s+.*>\s*\.env\b(?!\.sample)',  # echo > .env
                r'touch\s+.*\.env\b(?!\.sample)',  # touch .env
                r'cp\s+.*\.env\b(?!\.sample)',  # cp .env
                r'mv\s+.*\.env\b(?!\.sample)',  # mv .env
            ]

            for pattern in env_patterns:
                if re.search(pattern, command):
                    return True

    return False


def main():
    try:
        # Read JSON input from stdin
        input_data = json.load(sys.stdin)

        tool_name = input_data.get('tool_name', '')
        tool_input = input_data.get('tool_input', {})

        # Block Claude from touching the opt-out marker (human-only)
        marker = '.claude-allow-main-push'
        file_path = tool_input.get('file_path', '')
        command = tool_input.get('command', '') if tool_name == 'Bash' else ''
        if marker in file_path or marker in command:
            print(f"BLOCKED: {marker} is a human-only file. Ask the user to create it.", file=sys.stderr)
            sys.exit(2)

        # Check for .env file access (blocks access to sensitive environment files)
        if is_env_file_access(tool_name, tool_input):
            print("BLOCKED: Access to .env files containing sensitive data is prohibited", file=sys.stderr)
            print("Use .env.sample for template files instead", file=sys.stderr)
            sys.exit(2)  # Exit code 2 blocks tool call and shows error to Claude

        # Check for dangerous operations
        if tool_name == 'Bash':
            command = tool_input.get('command', '')

            # Block --no-verify flag
            if has_no_verify_flag(command):
                print("BLOCKED: commiting with --no-verify is not allowed! Fix the real issue", file=sys.stderr)
                sys.exit(2)  # Exit code 2 blocks tool call and shows error to Claude

            # Block pushing to main/master branch (unless target repo opts out)
            hook_cwd = input_data.get('cwd')
            if check_protected_push(command, base_cwd=hook_cwd if hook_cwd else _UNSET):
                print("BLOCKED: Pushing to main/master is not allowed! Create a feature branch and PR instead", file=sys.stderr)
                print("To opt out, create .claude-allow-main-push in the repo root", file=sys.stderr)
                sys.exit(2)

            # Block manipulation of git hooks
            git_hook_patterns = [
                r'\.git/hooks',  # Any access to .git/hooks directory
                r'mv\s+.*\.git/hooks',  # Move git hooks
                r'rm\s+.*\.git/hooks',  # Remove git hooks
                r'chmod\s+.*\.git/hooks',  # Change permissions on git hooks
                r'cp\s+.*\.git/hooks',  # Copy to/from git hooks
            ]

            for pattern in git_hook_patterns:
                if re.search(pattern, command):
                    print("BLOCKED: Manipulation of git hooks is not allowed! Hooks protect code quality", file=sys.stderr)
                    sys.exit(2)  # Exit code 2 blocks tool call and shows error to Claude

        sys.exit(0)

    except json.JSONDecodeError:
        # Gracefully handle JSON decode errors
        sys.exit(0)
    except Exception:
        # Handle any other errors gracefully
        sys.exit(0)


if __name__ == '__main__':
    main()
