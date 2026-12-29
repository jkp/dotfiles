#!/bin/bash
set -euo pipefail
export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

stray() {
  local p seen=" "
  for p in $(type -ap "$1"); do
    [ "$p" = "$HOME/.local/bin/$1" ] && continue
    case "$seen" in *" $p "*) continue ;; esac; seen+="$p "
    case "$p:$(readlink -f "$p" 2>/dev/null)" in "$HOME"/*|*:"$HOME"/*|*/homebrew/*|*Caskroom*|*Cellar*) echo "$p" ;; esac
  done
}
[ -z "$(stray claude)$(stray codex)" ] && exit 0

for pair in claude:@anthropic-ai/claude-code codex:@openai/codex; do
  bin=${pair%%:*} pkg=${pair#*:}
  [ -n "$(stray "$bin")" ] || continue
  [ -x "$HOME/.local/bin/$bin" ] || { echo "remove-stale-agent-shims: keeping $bin, no native ~/.local/bin/$bin" >&2; continue; }
  for p in $(stray "$bin"); do
    real="$(readlink -f "$p" 2>/dev/null || echo "$p")"
    echo "remove-stale-agent-shims: removing $bin at $p ($real)" >&2
    case "$p:$real" in
      */mise/shims/*)
        for inst in "${p%/shims/*}"/installs/*/*; do
          b="$inst/bin/$bin"; [ -e "$b" ] || b="$inst/node_modules/.bin/$bin"
          [ -e "$b" ] || continue
          if [[ "${inst%/*}" == */installs/npm-* ]]; then
            mise uninstall --all "npm:$pkg"
          elif [ -x "$inst/bin/npm" ] && [[ "$(readlink -f "$b")" == */node_modules/"$pkg"/* ]]; then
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
