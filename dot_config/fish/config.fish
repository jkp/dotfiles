# Use separate history file when running under Claude Code
if set -q CLAUDECODE
    set -g fish_history claude
end

if status is-interactive
    set -gx EDITOR ~/.bin/edit
    set -gx VISUAL $EDITOR
    set -gx PAGER less
    set -gx LESS '-F -g -i -M -R -S -w -X -z-4'
    set -gx CLICOLOR yes

    abbr --add e $EDITOR
    abbr --add c bat

    abbr --add cm chezmoi
    abbr --add cmc chezmoi-check
    abbr --add cmp 'chezmoi diff --reverse'  # "pending" - shows what re-add would pull in
    abbr --add dots cd ~/.local/share/chezmoi
    abbr --add mr mise run

    abbr --add gst git status
    abbr --add gl git log --oneline -n 20
    abbr --add gp git push
    abbr --add gc gib commit
end

# Activate mise if available: a real terminal gets direct PATH activation (live
# updates on each prompt); everything else gets shims so tool upgrades take effect
# without a restart. T3 Code snapshots PATH via `fish -ilc` with no TTY, which is
# interactive by flag, so is-interactive alone would freeze versioned install dirs.
if command -q mise
    if status is-interactive; and isatty stdin
        mise activate fish | source
    else
        mise activate fish --shims | source
    end
end

# Initialize zoxide if available
command -v zoxide &>/dev/null && zoxide init fish --cmd n | source

# Source 1Password plugins if available (macOS)
test -f ~/.config/op/plugins.sh && source ~/.config/op/plugins.sh
