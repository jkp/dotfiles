#!/bin/bash
# Claude Code and Codex live only in ~/.local/bin, from their official self-updating installers (see
# install-agent-harnesses). This removes any other copy on PATH, from mise, npm, bun or Homebrew, so
# an older one can't shadow the native binary or be picked up by a tool. It runs on every apply, and
# costs only bash built-ins when nothing else is installed. A copy is removed only where the native
# binary exists, so a host never loses its only harness. A copy it can't classify fails the apply.
set -euo pipefail
export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# Only this user's copies: under $HOME or Homebrew. A system path (e.g. /usr/local/bin/claude linking
# another account's install) belongs to Ansible or that account, not to these dotfiles.
stray() {
  local p seen=" "
  for p in $(type -ap "$1"); do
    [ "$p" = "$HOME/.local/bin/$1" ] && continue
    # PATH may list a directory twice (the shims, prepended above and already on the caller's PATH).
    case "$seen" in *" $p "*) continue ;; esac; seen+="$p "
    case "$p:$(readlink -f "$p" 2>/dev/null)" in "$HOME"/*|*:"$HOME"/*|*/homebrew/*|*Caskroom*|*Cellar*) echo "$p" ;; esac
  done
}
[ -z "$(stray claude)$(stray codex)" ] && exit 0

# The npm package; its last segment is also the Homebrew formula/cask name.
for pair in claude:@anthropic-ai/claude-code codex:@openai/codex; do
  bin=${pair%%:*} pkg=${pair#*:}
  [ -n "$(stray "$bin")" ] || continue
  [ -x "$HOME/.local/bin/$bin" ] || { echo "remove-stale-agent-shims: keeping $bin, no native ~/.local/bin/$bin" >&2; continue; }
  for p in $(stray "$bin"); do
    real="$(readlink -f "$p" 2>/dev/null || echo "$p")"
    echo "remove-stale-agent-shims: removing $bin at $p ($real)" >&2
    case "$p:$real" in
      */mise/shims/*)
        # mise shims every install's bins, active or not, so remove each install that provides $bin: a
        # node's bin/, or an npm-backend tool's node_modules/.bin/. A version symlink
        # (installs/node/22 -> 22.14.0) no longer provides it once its target has been removed.
        for inst in "${p%/shims/*}"/installs/*/*; do
          b="$inst/bin/$bin"; [ -e "$b" ] || b="$inst/node_modules/.bin/$bin"
          [ -e "$b" ] || continue
          if [[ "${inst%/*}" == */installs/npm-* ]]; then
            mise uninstall --all "npm:$pkg"
          elif [ -x "$inst/bin/npm" ] && [[ "$(readlink -f "$b")" == */node_modules/"$pkg"/* ]]; then
            # npm install -g into a mise node: that node's npm, with its node first on PATH.
            PATH="$inst/bin:$PATH" "$inst/bin/npm" uninstall -g "$pkg"
          else
            echo "remove-stale-agent-shims: don't know how to remove $b; remove it by hand" >&2; exit 1
          fi
        done
        mise reshim ;;
      */.bun/*)             bun remove -g "$pkg" ;;
      */node_modules/*)     "${real%%/lib/node_modules/*}/bin/npm" uninstall -g "$pkg" ;;
      *Cellar*)             brew uninstall --formula --force "${pkg##*/}" ;;
      */homebrew/*|*Caskroom*) brew uninstall --cask --force "${pkg##*/}" ;;
      *) echo "remove-stale-agent-shims: don't know how to remove $p; remove it by hand" >&2; exit 1 ;;
    esac
  done
  left="$(stray "$bin")"
  [ -z "$left" ] || { echo "remove-stale-agent-shims: $bin still installed at: $left" >&2; exit 1; }
done
