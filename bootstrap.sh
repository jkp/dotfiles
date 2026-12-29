#!/bin/bash
set -e

export PATH="$HOME/bin:$HOME/.local/bin:$PATH"
export DEBIAN_FRONTEND=noninteractive

BOOTSTRAP_FLAGS="$@"

echo "🚀 Bootstrapping dotfiles..."
echo

if [[ "$(uname)" == "Darwin" ]] && ! command -v brew &>/dev/null; then
    echo "🍺 Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)"
fi

if [[ "$(uname)" != "Darwin" ]] && ! command -v fish &>/dev/null; then
    echo "🐚 Installing fish shell..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq fish >/dev/null
fi

if [[ "$(uname)" != "Darwin" ]] && ! ldconfig -p 2>/dev/null | grep -q 'libatomic\.so\.1'; then
    echo "📦 Installing libatomic1 for Node..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq libatomic1 >/dev/null
fi

if ! command -v mise &>/dev/null; then
    echo "🔧 Installing mise..."
    curl -fsSL https://mise.run | sh
fi
eval "$("$HOME/.local/bin/mise" activate bash)"

if ! command -v chezmoi &>/dev/null; then
    echo "📦 Installing chezmoi..."
    curl -fsLS get.chezmoi.io | BINDIR="$HOME/.local/bin" sh
fi

if [[ "$(uname)" == "Darwin" ]] && ! command -v gh &>/dev/null; then
    echo "🐙 Installing GitHub CLI..."
    brew install gh
fi

if [[ "$(uname)" == "Darwin" ]] && [[ ! -s "$HOME/.config/chezmoi/key.txt" ]]; then
    if ! command -v op &>/dev/null; then
        echo "🔑 Installing 1Password CLI..."
        brew install --cask 1password-cli
    fi
    if ! op whoami &>/dev/null && [[ -z "$BOOTSTRAP_TEST" ]]; then
        echo "🔑 Signing in to 1Password (needed for the age key)..."
        if [[ -t 0 ]]; then
            eval "$(op signin)"
        else
            eval "$(op signin </dev/null)"
        fi
    fi
    if ! op whoami &>/dev/null; then
        echo "❌ The 1Password CLI isn't signed in, so the age key for encrypted dotfiles can't be fetched." >&2
        echo "   Unlock 1Password and approve the sign-in prompt (it may have been declined or timed out)," >&2
        echo "   check Settings → Developer → Integrate with 1Password CLI is on, then rerun." >&2
        exit 1
    fi
fi

echo "📂 Getting dotfiles..."
CHEZMOI_EXCLUDE=""
if [[ "$(uname)" != "Darwin" ]]; then
    CHEZMOI_EXCLUDE="--exclude=encrypted"
fi

if [ -d "$HOME/.local/share/chezmoi/.git" ]; then
    if [ -n "$DOTFILES_SOURCE" ]; then
        chezmoi apply --init --source "$DOTFILES_SOURCE" $CHEZMOI_EXCLUDE
    else
        chezmoi update --init $CHEZMOI_EXCLUDE
    fi
elif [ -n "$DOTFILES_SOURCE" ]; then
    echo "Copying dotfiles from $DOTFILES_SOURCE..."
    mkdir -p "$HOME/.local/share"
    cp -r "$DOTFILES_SOURCE" "$HOME/.local/share/chezmoi"
    chezmoi init --apply $CHEZMOI_EXCLUDE
else
    chezmoi init --apply jkp $CHEZMOI_EXCLUDE
fi

"$HOME/.local/bin/mise" trust ~/.local/share/chezmoi/mise.toml 2>/dev/null || true
"$HOME/.local/bin/mise" trust ~/.config/mise/config.toml 2>/dev/null || true

GITHUB_TOKEN_REF="op://Private/github-token/credential"
OP_ACCOUNT="$(sed -n 's/^onePasswordAccount: *"\([a-z0-9.-]*\)".*/\1/p' "$(dirname "$0")/.chezmoidata.yaml" 2>/dev/null)"
[[ -z "$OP_ACCOUNT" ]] || export OP_ACCOUNT
github_token_for_mise_only="${MISE_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
if [[ -z "$github_token_for_mise_only" ]] && command -v gh &>/dev/null && ! gh auth status &>/dev/null &&
    [[ -z "$BOOTSTRAP_TEST" ]] && [[ -t 0 ]]; then
    read -r -p "🐙 Log in to GitHub with gh, so installs don't hit GitHub rate limits? [Y/n] " answer || answer=n
    [[ "$answer" == [Nn]* ]] || gh auth login || true
fi
if [[ -z "$github_token_for_mise_only" ]] && command -v gh &>/dev/null && gh auth status &>/dev/null; then
    github_token_for_mise_only="$(gh auth token 2>/dev/null)" || github_token_for_mise_only=""
fi
if [[ -z "$github_token_for_mise_only" ]] && command -v op &>/dev/null && op whoami &>/dev/null; then
    github_token_for_mise_only="$(op read "$GITHUB_TOKEN_REF" 2>/dev/null)" || github_token_for_mise_only=""
fi
if [[ -z "$github_token_for_mise_only" ]]; then
    echo "⚠️  No GitHub token (gh isn't logged in and 1Password has none at $GITHUB_TOKEN_REF)." >&2
    echo "⚠️  mise may hit GitHub rate limits (HTTP 403). If it does: gh auth login, then rerun." >&2
fi

echo
echo "⚙️  Running mise bootstrap tasks..."
cd ~/.local/share/chezmoi
if ! MISE_GITHUB_TOKEN="$github_token_for_mise_only" mise run bootstrap $BOOTSTRAP_FLAGS; then
    echo "❌ Bootstrap failed: fix the errors above, then rerun." >&2
    exit 1
fi

echo

if [[ -z "$BOOTSTRAP_TEST" ]] && [[ -t 0 ]]; then
    exec fish
fi
