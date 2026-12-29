function chezmoi-check
    set -l verbose false
    set -l quiet false
    for arg in $argv
        test "$arg" = "--verbose" -o "$arg" = "-v" && set verbose true
        test "$arg" = "--quiet" -o "$arg" = "-q" && set quiet true
    end

    set -l chezmoi_args
    if test (uname -s) = Linux
        set chezmoi_args --exclude=encrypted
    end

    set -l drift (chezmoi status $chezmoi_args)
    or begin
        echo "chezmoi-check: drift check failed" >&2
        return 1
    end
    set drift (string match -v ' R *' -- $drift)
    set -l git_status (git -C ~/.local/share/chezmoi status --porcelain)
    or return 1
    set -l managed (chezmoi managed $chezmoi_args)
    or return 1
    set -l managed_dirs (printf '%s\n' $managed | grep -o '^\.[^/]*' | sort -u)
    set -l dir_paths
    for dir in $managed_dirs
        test -d ~/$dir && set -a dir_paths ~/$dir
    end
    set -l unmanaged_items (chezmoi-unmanaged --filter $dir_paths)
    or begin
        echo "chezmoi-check: unmanaged check failed" >&2
        return 1
    end

    set -l untracked
    set -l files_to_check
    for item in $unmanaged_items
        if test -d ~/$item
            set -a untracked "$item/ [dir]"
        else
            set -a files_to_check $item
        end
    end

    if test -n "$files_to_check"
        set -l binaries (file -L (printf "$HOME/%s\n" $files_to_check) 2>/dev/null | grep -E ": .* (Mach-O|ELF)|: (Mach-O|ELF)" | cut -d: -f1 | sed "s|$HOME/||")

        set -l scripts
        for f in $files_to_check
            contains -- $f $binaries || set -a scripts $f
        end

        set -l installed
        if test -n "$scripts"
            set installed (awk 'FNR==1 { if (/(pipx|uvenv|uv\/tools|venv|\/Applications\/)/) print FILENAME; nextfile }' (printf "$HOME/%s\n" $scripts) 2>/dev/null | sed "s|$HOME/||")
        end

        for item in $files_to_check
            contains -- $item $binaries && continue
            contains -- $item $installed && continue
            set -a untracked $item
        end
    end

    set -l drift_count (count $drift)
    set -l untracked_count (count $untracked)
    set -l git_count (count $git_status)
    set -l has_issues (test -n "$drift" -o -n "$untracked" -o -n "$git_status" && echo true || echo false)

    if test "$quiet" = true
        if test "$has_issues" = true
            set -l parts
            test $drift_count -gt 0 && set -a parts (set_color yellow)"$drift_count drifted"(set_color normal)
            test $untracked_count -gt 0 && set -a parts (set_color cyan)"$untracked_count untracked"(set_color normal)
            test $git_count -gt 0 && set -a parts (set_color red)"$git_count uncommitted"(set_color normal)
            echo "📦 "(string join " · " $parts)" "(set_color brblack)"(cmc -v)"(set_color normal)
        end
        return
    end

    if test -n "$drift"
        echo "⚠️  drifted from chezmoi source:"
        printf '    %s\n' $drift
    end

    if test -n "$untracked"
        echo "⚠️  untracked dotfiles:"
        if test "$verbose" = true
            printf '    ~/%s\n' $untracked
        else
            set -l config_dirs
            set -l other_items
            set -l collapse_threshold 5

            for item in $untracked
                if string match -q '.config/*' (string replace -r ' \[dir\]$' '' $item)
                    set -a config_dirs $item
                else
                    set -a other_items $item
                end
            end

            set -l config_count (count $config_dirs)
            set -l collapsed false
            if test $config_count -gt $collapse_threshold
                echo "    ~/.config/ [$config_count app configs]"
                set collapsed true
            else if test $config_count -gt 0
                printf '    ~/%s\n' $config_dirs
            end

            if test (count $other_items) -gt 0
                printf '    ~/%s\n' $other_items
            end

            if test "$collapsed" = true
                echo "    (use -v to see all)"
            end
        end
    end

    if test -n "$git_status"
        echo "⚠️  uncommitted changes in chezmoi repo:"
        printf '    %s\n' $git_status
    end

    if test "$has_issues" = true
        echo "   run: chezmoi-commit"
    end
end
