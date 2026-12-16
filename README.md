# Dotfiles

Personal dotfiles managed with [chezmoi](https://www.chezmoi.io/).

## Bootstrap

One-liner to set up a new machine (installs mise, chezmoi, fish, and applies dotfiles):

```bash
sh -c "$(curl -fsSL https://raw.githubusercontent.com/jkp/dotfiles/main/bootstrap.sh)"
```

For personal machines with full tooling (adds Homebrew packages, tmux, etc):

```bash
sh -c "$(curl -fsSL https://raw.githubusercontent.com/jkp/dotfiles/main/bootstrap.sh)" -- --full
```

## Testing

Test bootstrap in a fresh Docker container:

```bash
mise run test
```

## coord hooks

On the hosts in `.chezmoidata.yaml` (`coord.hosts`), Claude, Codex, and Antigravity run the pinned `coord hook` on
launches, merges and the other calls coord guards; without it, launches and merges are denied. To turn the hooks off
at once, with no apply or restart (fish):

```fish
coord disable   # off (writes ~/.config/coord/hooks-off)
coord enable    # back on
```

`COORD_HOOKS_OFF=1` in the environment T3 Code starts with does the same.


## Time Machine development exclusions

Add one absolute checkout path per line to `~/.config/backup-exclusions/repos` to
include all its registered worktrees in the nightly sweep. Asimov supplies the
default patterns. An optional `.backup-exclusions` in a registered checkout can
add one relative directory glob per line, such as `artifacts/target-*`. Extra
matches must be ignored by Git and contain no tracked files.

To queue one checkout immediately, run `backup-exclusions /path/to/checkout`.
