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

On the hosts in `.chezmoidata.yaml` (`coord.hosts`), Claude and Codex run `coord hook` on delegates, launches,
questions and prompts. To turn them off at once, with no apply or restart (fish):

```fish
touch ~/.config/coord/hooks-off   # off
rm ~/.config/coord/hooks-off      # back on
```

`COORD_HOOKS_OFF=1` in the environment T3 Code starts with does the same.
