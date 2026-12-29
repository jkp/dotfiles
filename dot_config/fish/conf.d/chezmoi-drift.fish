if test "$CI" = true
    chezmoi-check -q
    exit
end
# Constraint: T3 Code probes PATH with `fish -ilc` and no TTY, which is interactive by flag; that probe must print nothing and start nothing.
if not status is-interactive; or not isatty stdin
    exit
end

set -l cache_dir ~/.cache
set -q XDG_CACHE_HOME && set cache_dir $XDG_CACHE_HOME
set -l cache $cache_dir/chezmoi-check
test -f $cache && cat $cache
mkdir -p $cache_dir
set -l fish (status fish-path)
set -l partial_summary_of_this_shell $cache.$fish_pid
$fish -c 'chezmoi-check -q >$argv[1] 2>&1; mv -f $argv[1] $argv[2]' $partial_summary_of_this_shell $cache </dev/null &>/dev/null &
disown
