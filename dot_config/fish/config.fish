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
    abbr --add cmp 'chezmoi diff --reverse'
    abbr --add dots cd ~/.local/share/chezmoi
    abbr --add mr mise run

    abbr --add gst git status
    abbr --add gl git log --oneline -n 20
    abbr --add gp git push
    abbr --add gc gib commit
end

# Constraint: T3 Code, the agent app, records PATH from `fish -ilc` with no TTY, which counts as interactive.
# Without mise's shims, that recorded PATH holds versioned install directories that a tool upgrade removes.
if command -q mise
    if status is-interactive; and isatty stdin
        mise activate fish | source
    else
        mise activate fish --shims | source
    end
end

command -v zoxide &>/dev/null && zoxide init fish --cmd n | source

test -f ~/.config/op/plugins.sh && source ~/.config/op/plugins.sh
