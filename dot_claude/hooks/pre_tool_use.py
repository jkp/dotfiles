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

PROTECTED = {'main', 'master'}
GIT_GLOBAL_VAL_FLAGS = {'--namespace', '--super-prefix', '--attr-source'}
GIT_PUSH_VAL_FLAGS = {'--repo', '--receive-pack', '--exec', '-o', '--push-option', '--recurse-submodules'}
PUSH_CFG_PREFIXES = ('push.', 'remote.', 'branch.', 'alias.')
KNOWN_NON_PUSH_GIT = {
    'add', 'am', 'apply', 'archive', 'bisect', 'blame', 'branch', 'bundle', 'cat-file', 'checkout',
    'cherry-pick', 'clean', 'clone', 'commit', 'config', 'describe', 'diff', 'fetch', 'format-patch',
    'fsck', 'gc', 'grep', 'hash-object', 'init', 'log', 'ls-files', 'ls-remote', 'ls-tree',
    'maintenance', 'merge', 'mv', 'notes', 'prune', 'pull', 'range-diff', 'rebase', 'reflog',
    'remote', 'repack', 'reset', 'restore', 'rev-list', 'rev-parse', 'revert', 'rm', 'shortlog',
    'show', 'sparse-checkout', 'stash', 'status', 'submodule', 'switch', 'tag', 'verify-commit',
    'verify-tag', 'worktree',
}
ENV_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=(.*)$', re.DOTALL)
REDIR_OP_RE = re.compile(r'^(?:\d+)?(?:>>?|<<?|[<>]&|&>>?|<>|<<<)$')
CONTROL_FLOW_KW = {'if', 'for', 'while', 'until', 'case', 'then', 'do', 'else', 'elif', 'fi', 'done', 'esac'}
_UNSET = object()


def _run_git(args, cwd=None, git_dir=None, work_tree=None):
    """Run a bounded git subprocess against the target repo; return stripped stdout or None."""
    if cwd is None and git_dir is None:
        return None
    cmd = ['git']
    if cwd is not None:
        if not cwd.exists():
            return None
        cmd += ['-C', str(cwd)]
    if git_dir is not None:
        cmd += ['--git-dir', str(git_dir)]
    if work_tree is not None:
        cmd += ['--work-tree', str(work_tree)]
    try:
        return subprocess.run(cmd + args, capture_output=True, text=True, check=True, timeout=5).stdout.strip()
    except (subprocess.SubprocessError, OSError):
        return None


def _git_identity(cwd=None, git_dir=None, work_tree=None):
    out = _run_git(['rev-parse', '--path-format=absolute', '--git-dir', '--git-common-dir'], cwd, git_dir, work_tree)
    lines = out.splitlines() if out else []
    return (Path(lines[0]).resolve(), Path(lines[1]).resolve()) if len(lines) >= 2 else None


def _is_opted_out(cwd, git_dir, work_tree):
    """Honor `.claude-allow-main-push` only on a worktree belonging to the SAME target git repo."""
    target_id = _git_identity(cwd, git_dir, work_tree)
    if target_id is None:
        return False
    target_gd = target_id[0]
    candidate = None
    if git_dir is None:
        top = _run_git(['rev-parse', '--show-toplevel'], cwd=cwd, work_tree=work_tree)
        candidate = Path(top) if top else None
    elif work_tree is not None:
        candidate = work_tree
    elif target_gd.name == '.git':
        candidate = target_gd.parent
    elif (target_gd / 'gitdir').is_file():
        try:
            candidate = Path((target_gd / 'gitdir').read_text().strip()).parent
        except OSError:
            candidate = None
    if candidate is None or not (candidate / '.claude-allow-main-push').exists():
        return False
    cand_id = _git_identity(cwd=candidate)
    return cand_id is not None and cand_id[0] == target_gd


def _scan_cmd_subst(s, idx):
    """Scan `$(...)` starting at `$`; return (inner, next_idx, ok)."""
    n, start, i, depth, q = len(s), idx + 2, idx + 2, 1, None
    while i < n and depth > 0:
        ch = s[i]
        if q:
            if q == '"' and ch == '\\' and i + 1 < n:
                i += 2
                continue
            if ch == q:
                q = None
        elif ch == '\\' and i + 1 < n:
            i += 2
            continue
        elif ch in "'\"":
            q = ch
        elif ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
        i += 1
    return (s[start:i - 1], i, True) if (depth == 0 and q is None) else ('', n, False)


def _scan_backtick(s, idx, in_dq):
    """Scan `` `...` `` starting at opening backtick; return (inner, next_idx, ok)."""
    n, i, out = len(s), idx + 1, []
    esc = ('\\', '`', '$', '"') if in_dq else ('\\', '`', '$')
    while i < n:
        ch = s[i]
        if ch == '\\' and i + 1 < n and s[i + 1] in esc:
            out.append(s[i + 1])
            i += 2
            continue
        if ch == '`':
            return ''.join(out), i + 1, True
        out.append(ch)
        i += 1
    return '', n, False


def _tokenize(command):
    """POSIX-style scanner joining adjacent quoted/unquoted chunks and capturing `$(...)`/backtick bodies."""
    tokens, n, i, ok = [], len(command), 0, True
    while i < n:
        ch = command[i]
        if ch in ' \t\r':
            i += 1
            continue
        if ch == '\\' and i + 1 < n and command[i + 1] == '\n':
            i += 2
            continue
        if ch == '#':
            while i < n and command[i] != '\n':
                i += 1
            continue
        if ch == '\n':
            tokens.append(('OP', '\n'))
            i += 1
            continue
        if command[i:i + 2] in ('&&', '||', ';;'):
            tokens.append(('OP', command[i:i + 2]))
            i += 2
            continue
        if ch in ';|()' or (ch == '&' and command[i:i + 2] != '&>'):
            tokens.append(('OP', ch))
            i += 1
            continue

        buf, substs, has_exp, tilde, quote, started = [], [], False, (ch == '~'), None, False
        j = i
        while j < n and command[j].isdigit():
            j += 1
        is_redir = ch in '><' or command[i:i + 2] == '&>' or (j > i and j < n and command[j] in '><')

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
                    quote, i = None, i + 1
                elif ch == '\\' and i + 1 < n:
                    nxt = command[i + 1]
                    if nxt != '\n':
                        buf.append(nxt if nxt in '"\\$`' else '\\' + nxt)
                    i += 2
                elif ch == '$' and command[i:i + 2] == '$(':
                    has_exp = True
                    inner, i, sub_ok = _scan_cmd_subst(command, i)
                    ok &= sub_ok
                    if sub_ok:
                        substs.append(inner)
                    buf.append('$(...)')
                elif ch == '`':
                    has_exp = True
                    inner, i, sub_ok = _scan_backtick(command, i, True)
                    ok &= sub_ok
                    if sub_ok:
                        substs.append(inner)
                    buf.append('`...`')
                else:
                    if ch == '$':
                        has_exp = True
                    buf.append(ch)
                    i += 1
                continue

            if ch in ' \t\r\n;|()':
                break
            if ch in '><' and started and not is_redir:
                break
            if ch == '&':
                prev = buf[-1] if buf else ''
                if prev in '><' or (not started and command[i:i + 2] == '&>'):
                    buf.append(ch)
                    started, i = True, i + 1
                    continue
                break

            started = True
            if ch in "'\"":
                quote, i = ch, i + 1
            elif ch == '\\' and i + 1 < n:
                if command[i + 1] != '\n':
                    buf.append(command[i + 1])
                i += 2
            elif ch == '$' and command[i:i + 2] == '$(':
                has_exp = True
                inner, i, sub_ok = _scan_cmd_subst(command, i)
                ok &= sub_ok
                if sub_ok:
                    substs.append(inner)
                buf.append('$(...)')
            elif ch == '`':
                has_exp = True
                inner, i, sub_ok = _scan_backtick(command, i, False)
                ok &= sub_ok
                if sub_ok:
                    substs.append(inner)
                buf.append('`...`')
            else:
                if ch == '$':
                    has_exp = True
                buf.append(ch)
                i += 1

        if quote is not None:
            ok = False
        tokens.append(('WORD', ''.join(buf), has_exp, tilde, is_redir, tuple(substs)))
    return tokens, ok


def _resolve_path(base, text, has_exp, tilde):
    if has_exp:
        return None
    if text == '':
        return base
    if tilde and text.startswith('~'):
        exp = os.path.expanduser(text)
        return None if exp.startswith('~') else Path(os.path.normpath(exp))
    p = Path(text)
    if p.is_absolute():
        return Path(os.path.normpath(str(p)))
    return None if base is None else Path(os.path.normpath(os.path.join(str(base), text)))


def _norm_branch(ref):
    ref = ref.lstrip('+')
    return ref[len('refs/heads/'):] if ref.startswith('refs/heads/') else ref


def _is_refspec_safe(rs, has_exp, branch, delete_mode=False):
    """Return True only when refspec is proven not to target main/master."""
    if not rs or rs in (':', '+:') or '*' in rs:
        return False
    if delete_mode:
        if has_exp or ':' in rs:
            return False
        dst = rs.lstrip('+')
    elif ':' in rs:
        _, dst = rs.split(':', 1)
        if not dst or (has_exp and ('$' in dst or '`' in dst)):
            return False
    elif has_exp:
        return False
    else:
        dst = rs.lstrip('+')

    dst = dst.lstrip('+')
    if dst.startswith('refs/') and not dst.startswith('refs/heads/'):
        return True
    name = _norm_branch(dst)
    if name in PROTECTED:
        return False
    if name in ('HEAD', '@'):
        return bool(branch and branch not in PROTECTED and branch != 'HEAD')
    return True


def _bare_push_safe(remote_arg, cwd, git_dir, work_tree):
    """Return True only when a bare `git push` / `git push <remote>` cannot hit main/master."""
    branch = _run_git(['rev-parse', '--abbrev-ref', 'HEAD'], cwd, git_dir, work_tree)
    if not branch or branch in PROTECTED or branch == 'HEAD':
        return False
    remote = remote_arg or (
        _run_git(['config', '--get', f'branch.{branch}.pushRemote'], cwd, git_dir, work_tree)
        or _run_git(['config', '--get', 'remote.pushDefault'], cwd, git_dir, work_tree)
        or _run_git(['config', '--get', f'branch.{branch}.remote'], cwd, git_dir, work_tree)
        or 'origin'
    )
    if _run_git(['config', '--bool', '--get', f'remote.{remote}.mirror'], cwd, git_dir, work_tree) == 'true':
        return False
    cfg = _run_git(['config', '--get-all', f'remote.{remote}.push'], cwd, git_dir, work_tree)
    if cfg:
        return all(_is_refspec_safe(line.strip(), False, branch) for line in cfg.splitlines() if line.strip())
    default = _run_git(['config', '--get', 'push.default'], cwd, git_dir, work_tree) or 'simple'
    if default in ('current', 'nothing'):
        return True
    if default in ('simple', 'upstream', 'tracking'):
        merge = _run_git(['config', '--get', f'branch.{branch}.merge'], cwd, git_dir, work_tree)
        return not (merge and _norm_branch(merge) in PROTECTED)
    return False  # `matching` or unknown -> fail closed


def _check_git_push(words, cwd, env_gd, env_wt, env_cfg_override=False, from_xargs=False):
    """Return True if `words` is a `git ... push` (or risky alias/override) that must be BLOCKED."""
    if not words or words[0][1] or os.path.basename(words[0][0]) != 'git':
        return False

    c_args, raw_gd, raw_wt, i, subcmd = [], env_gd, env_wt, 1, None
    has_push_cfg = has_alias_cfg = False

    def note_cfg(kv, exp):
        nonlocal has_push_cfg, has_alias_cfg
        key = kv.split('=', 1)[0].strip().lower()
        if exp or key.startswith(PUSH_CFG_PREFIXES):
            has_push_cfg = True
        if exp or key.startswith('alias.'):
            has_alias_cfg = True

    while i < len(words):
        t, exp = words[i][0], words[i][1]
        if t == '-C':
            c_args.append(words[i + 1][:3] if i + 1 < len(words) else (None, True, False))
            i += 2
        elif t in ('--git-dir', '--work-tree') or t.startswith(('--git-dir=', '--work-tree=')):
            val = (t.split('=', 1)[1], exp, False) if '=' in t else (words[i + 1][:3] if i + 1 < len(words) else (None, True, False))
            i += 1 if '=' in t else 2
            raw_gd, raw_wt = (val, raw_wt) if t.startswith('--git-dir') else (raw_gd, val)
        elif t == '-c' or (t.startswith('-c') and len(t) > 2):
            if t == '-c':
                kv, kexp = (words[i + 1][0], words[i + 1][1]) if i + 1 < len(words) else ('', True)
                i += 2
            else:
                kv, kexp, i = t[2:], exp, i + 1
            note_cfg(kv, kexp)
        elif t == '--config-env' or t.startswith('--config-env='):
            if '=' in t:
                kv, kexp, i = t.split('=', 1)[1], exp, i + 1
            else:
                kv, kexp = (words[i + 1][0], words[i + 1][1]) if i + 1 < len(words) else ('', True)
                i += 2
            note_cfg(kv, kexp)
        elif t in GIT_GLOBAL_VAL_FLAGS:
            i += 2
        elif t.startswith('-'):
            i += 1
        else:
            subcmd, i = t, i + 1
            break

    # Git applies all -C flags before resolving relative --git-dir / --work-tree paths.
    eff_dir = cwd
    for ct, ce, cti in c_args:
        eff_dir = None if ct is None else _resolve_path(eff_dir, ct, ce, cti)
    git_dir = None if raw_gd is None else (None if raw_gd[0] is None else _resolve_path(eff_dir, *raw_gd))
    work_tree = None if raw_wt is None else (None if raw_wt[0] is None else _resolve_path(eff_dir, *raw_wt))
    unresolved = (eff_dir is None) or (raw_gd is not None and git_dir is None) or (raw_wt is not None and work_tree is None)

    if subcmd != 'push':
        if (has_alias_cfg or env_cfg_override) and subcmd is not None and subcmd not in KNOWN_NON_PUSH_GIT:
            return not (not unresolved and _is_opted_out(eff_dir, git_dir, work_tree))
        return False

    if not unresolved and _is_opted_out(eff_dir, git_dir, work_tree):
        return False
    if has_push_cfg or env_cfg_override or from_xargs:
        return True

    has_repo = pushes_all = delete_mode = end_opts = False
    repo_val, pos, j = None, [], i
    while j < len(words):
        t, exp = words[j][0], words[j][1]
        if not end_opts and t == '--':
            end_opts, j = True, j + 1
        elif not end_opts and t.startswith('-'):
            if t in ('--all', '--branches', '--mirror'):
                pushes_all, j = True, j + 1
            elif t in ('-d', '--delete'):
                delete_mode, j = True, j + 1
            elif t == '--repo' or t.startswith('--repo='):
                has_repo = True
                repo_val = (t.split('=', 1)[1], exp) if '=' in t else (words[j + 1][:2] if j + 1 < len(words) else ('', True))
                j += 1 if '=' in t else 2
            else:
                j += 2 if t in GIT_PUSH_VAL_FLAGS else 1
        else:
            pos.append((t, exp))
            j += 1

    if pushes_all:
        return True
    remote = repo_val if has_repo else (pos[0] if pos else None)
    refspecs = pos if has_repo else pos[1:]
    if refspecs:
        branch = None if unresolved else _run_git(['rev-parse', '--abbrev-ref', 'HEAD'], eff_dir, git_dir, work_tree)
        return any(not _is_refspec_safe(rs, exp, branch, delete_mode=delete_mode) for rs, exp in refspecs)
    if delete_mode or unresolved:
        return True
    if remote is not None and (remote[1] or _norm_branch(remote[0]) in PROTECTED):
        return True
    return not _bare_push_safe(remote[0] if remote else None, eff_dir, git_dir, work_tree)


def _strip_segment(words, cwd):
    """Strip redirections, keywords, env assignments, and `env` wrapper; return segment metadata."""
    cleaned, stdin_redir, i = [], False, 0
    while i < len(words):
        if words[i][3]:
            stdin_redir |= ('<' in words[i][0])
            i += 2 if REDIR_OP_RE.match(words[i][0]) else 1
        else:
            cleaned.append(words[i])
            i += 1

    eff_cwd, saw_cf, env_cfg, i = cwd, False, False, 0
    env_vars = {'GIT_DIR': None, 'GIT_WORK_TREE': None, 'OLDPWD': _UNSET}

    def rec_env(t, exp):
        nonlocal env_cfg
        k, v = t.split('=', 1)
        if k in ('GIT_DIR', 'GIT_WORK_TREE'):
            env_vars[k] = (v, exp, False)
        elif k == 'OLDPWD':
            env_vars['OLDPWD'] = _resolve_path(eff_cwd, v, exp, False) if v else None
        elif k in ('GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS'):
            env_cfg = True

    while i < len(cleaned):
        t, exp = cleaned[i][0], cleaned[i][1]
        if not exp and t in (CONTROL_FLOW_KW | {'{', '}', '!'}):
            saw_cf |= (t in CONTROL_FLOW_KW)
            i += 1
        elif ENV_RE.match(t):
            rec_env(t, exp)
            i += 1
        elif not exp and t in ('command', 'builtin', 'time', 'nohup', 'exec'):
            i += 1
        elif not exp and t == 'env':
            i += 1
            while i < len(cleaned):
                et, eexp = cleaned[i][0], cleaned[i][1]
                if et == '--':
                    i += 1
                    break
                if et in ('-u', '--unset'):
                    i += 2
                elif et in ('-C', '--chdir') or et.startswith('--chdir='):
                    eff_cwd = _resolve_path(eff_cwd, et.split('=', 1)[1], eexp, False) if '=' in et else (_resolve_path(eff_cwd, *cleaned[i + 1][:3]) if i + 1 < len(cleaned) else None)
                    i += 1 if '=' in et else 2
                elif et.startswith('-'):
                    i += 1
                elif ENV_RE.match(et):
                    rec_env(et, eexp)
                    i += 1
                else:
                    break
        else:
            break

    end = len(cleaned)
    while end > i and not cleaned[end - 1][1] and cleaned[end - 1][0] in ('}', 'fi', 'done', 'esac'):
        saw_cf |= (cleaned[end - 1][0] in CONTROL_FLOW_KW)
        end -= 1
    return cleaned[i:end], eff_cwd, env_vars['GIT_DIR'], env_vars['GIT_WORK_TREE'], env_vars['OLDPWD'], env_cfg, saw_cf, stdin_redir


def _apply_dir_cmd(cmd, args, cwd, oldpwd, dirstack):
    if cmd == 'popd':
        return (dirstack.pop(), cwd) if dirstack else (None, cwd)
    if cmd == 'pushd':
        if not args or args[0][0].startswith('-'):
            return None, cwd
        dirstack.append(cwd)
        return _resolve_path(cwd, *args[0][:3]), cwd
    i = 0
    while i < len(args) and args[i][0] in ('-L', '-P', '--'):
        flag, i = args[i][0], i + 1
        if flag == '--':
            break
    if i >= len(args):
        return Path.home(), cwd
    t, exp, tilde = args[i][:3]
    if t == '-' and not exp:
        return oldpwd, cwd
    return (cwd, oldpwd) if (t == '' and not exp) else (_resolve_path(cwd, t, exp, tilde), cwd)


def check_protected_push(command, base_cwd=_UNSET, _depth=0):
    """Return True if ANY `git push` in `command` targets main/master without a verified opt-out."""
    if _depth > 5:
        return True
    cwd = Path.cwd() if base_cwd is _UNSET else (None if base_cwd is None else Path(base_cwd))
    oldpwd = Path(os.path.normpath(os.environ['OLDPWD'])) if os.environ.get('OLDPWD') else None
    dirstack, subshells, list_has_prior, dir_changed, dir_dirty = [], [], False, False, False

    tokens, ok = _tokenize(command)
    if not ok:
        return bool(re.search(r'\bgit\b.*\bpush\b', command, re.DOTALL))

    segments, cur = [], []
    for tok in tokens:
        if tok[0] == 'WORD':
            cur.append(tok[1:])
        else:
            segments.append((cur, tok[1]))
            cur = []
    if cur:
        segments.append((cur, None))

    after_pipe = False
    for words, op in segments:
        in_pipe = after_pipe or (op == '|')
        if words:
            # Inspect every `$(...)` and backtick command substitution in this segment first.
            for w in words:
                for sub in w[4]:
                    if check_protected_push(sub, base_cwd=cwd, _depth=_depth + 1):
                        return True

            cleaned, seg_cwd, env_gd, env_wt, seg_old, env_cfg, saw_cf, stdin_redir = _strip_segment(words, cwd)
            dir_dirty |= saw_cf
            if cleaned:
                cmd, cmd_exp = cleaned[0][0], cleaned[0][1]
                base_cmd = os.path.basename(cmd) if not cmd_exp else ''
                if not cmd_exp and cmd in ('cd', 'pushd', 'popd'):
                    if not in_pipe:
                        eff_old = oldpwd if seg_old is _UNSET else seg_old
                        new_cwd, next_old = _apply_dir_cmd(cmd, cleaned[1:], cwd, eff_old, dirstack)
                        if new_cwd is not None and not new_cwd.is_dir():
                            new_cwd = None
                        oldpwd, dir_changed = next_old, True
                        if op == '||':
                            cwd, dir_dirty = None, True
                        else:
                            cwd = new_cwd
                            dir_dirty |= list_has_prior or saw_cf
                elif not cmd_exp and cmd == 'eval':
                    eval_args = cleaned[2:] if len(cleaned) > 1 and cleaned[1][0] == '--' else cleaned[1:]
                    if eval_args and check_protected_push(' '.join(w[0] for w in eval_args), base_cwd=seg_cwd, _depth=_depth + 1):
                        return True
                elif base_cmd in ('sh', 'bash', 'zsh', 'fish'):
                    for k in range(1, len(cleaned) - 1):
                        f = cleaned[k][0]
                        if not cleaned[k][1] and f.startswith('-') and not f.startswith('--') and 'c' in f[1:]:
                            if check_protected_push(cleaned[k + 1][0], base_cwd=seg_cwd, _depth=_depth + 1):
                                return True
                            break
                elif base_cmd == 'git':
                    if _check_git_push(cleaned, seg_cwd, env_gd, env_wt, env_cfg_override=env_cfg):
                        return True
                else:
                    # Wrapped git or shell -c invocations (timeout, gtimeout, sudo, nice, mise exec --, xargs, ...).
                    from_xargs = (base_cmd == 'xargs' and (after_pipe or stdin_redir))
                    wrap_cfg = env_cfg
                    for idx in range(1, len(cleaned)):
                        wt, wexp = cleaned[idx][0], cleaned[idx][1]
                        if ENV_RE.match(wt) and wt.split('=', 1)[0] in ('GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS'):
                            wrap_cfg = True
                        if not wexp and os.path.basename(wt) == 'git':
                            if _check_git_push(cleaned[idx:], seg_cwd, env_gd, env_wt, env_cfg_override=wrap_cfg, from_xargs=from_xargs):
                                return True
                            break
                        if not wexp and os.path.basename(wt) in ('sh', 'bash', 'zsh', 'fish'):
                            for k in range(idx + 1, len(cleaned) - 1):
                                f = cleaned[k][0]
                                if not cleaned[k][1] and f.startswith('-') and not f.startswith('--') and 'c' in f[1:]:
                                    if check_protected_push(cleaned[k + 1][0], base_cwd=seg_cwd, _depth=_depth + 1):
                                        return True
                                    break
                            break
            elif not in_pipe and seg_old is not _UNSET and op != '||':
                oldpwd = seg_old

        if op == '(':
            subshells.append((cwd, oldpwd, list(dirstack), list_has_prior, dir_changed, dir_dirty))
            list_has_prior = dir_changed = dir_dirty = after_pipe = False
        elif op == ')':
            if subshells:
                cwd, oldpwd, dirstack, list_has_prior, dir_changed, dir_dirty = subshells.pop()
            after_pipe = False
        elif op == '|':
            after_pipe = True
        elif op == '&&':
            list_has_prior, after_pipe = True, False
        elif op == '||':
            list_has_prior, after_pipe = True, False
            if dir_changed or dir_dirty:
                cwd, dir_dirty = None, True
        elif op in (';', '\n', '&'):
            if dir_dirty:
                cwd = None
            list_has_prior = dir_changed = dir_dirty = after_pipe = False
    return False


def has_no_verify_flag(command):
    return '--no-verify' in ' '.join(command.split())


def is_env_file_access(tool_name, tool_input):
    """Check if any tool is trying to access .env files containing sensitive data."""
    if tool_name in ['Read', 'Edit', 'MultiEdit', 'Write']:
        file_path = tool_input.get('file_path', '')
        return '.env' in file_path and not file_path.endswith('.env.sample')
    if tool_name == 'Bash':
        command = tool_input.get('command', '')
        env_patterns = [
            r'\b\.env\b(?!\.sample)', r'cat\s+.*\.env\b(?!\.sample)',
            r'echo\s+.*>\s*\.env\b(?!\.sample)', r'touch\s+.*\.env\b(?!\.sample)',
            r'cp\s+.*\.env\b(?!\.sample)', r'mv\s+.*\.env\b(?!\.sample)',
        ]
        return any(re.search(p, command) for p in env_patterns)
    return False


def main():
    try:
        input_data = json.load(sys.stdin)
    except json.JSONDecodeError:
        sys.exit(0)

    tool_name = input_data.get('tool_name', '')
    tool_input = input_data.get('tool_input', {})
    marker = '.claude-allow-main-push'
    file_path = tool_input.get('file_path', '')
    command = tool_input.get('command', '') if tool_name == 'Bash' else ''

    if marker in file_path or marker in command:
        print(f"BLOCKED: {marker} is a human-only file. Ask the user to create it.", file=sys.stderr)
        sys.exit(2)
    if is_env_file_access(tool_name, tool_input):
        print("BLOCKED: Access to .env files containing sensitive data is prohibited", file=sys.stderr)
        print("Use .env.sample for template files instead", file=sys.stderr)
        sys.exit(2)

    if tool_name == 'Bash':
        if has_no_verify_flag(command):
            print("BLOCKED: commiting with --no-verify is not allowed! Fix the real issue", file=sys.stderr)
            sys.exit(2)
        hook_cwd = input_data.get('cwd')
        try:
            blocked = check_protected_push(command, base_cwd=hook_cwd if hook_cwd else _UNSET)
        except Exception as exc:
            print(f"BLOCKED: Push guard failed while inspecting command: {exc}", file=sys.stderr)
            sys.exit(2)
        if blocked:
            print("BLOCKED: Pushing to main/master is not allowed! Create a feature branch and PR instead", file=sys.stderr)
            print("To opt out, create .claude-allow-main-push in the repo root", file=sys.stderr)
            sys.exit(2)
        for pattern in (r'\.git/hooks', r'mv\s+.*\.git/hooks', r'rm\s+.*\.git/hooks', r'chmod\s+.*\.git/hooks', r'cp\s+.*\.git/hooks'):
            if re.search(pattern, command):
                print("BLOCKED: Manipulation of git hooks is not allowed! Hooks protect code quality", file=sys.stderr)
                sys.exit(2)

    sys.exit(0)


if __name__ == '__main__':
    main()
