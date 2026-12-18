#!/bin/bash
# The modify script pins providerInstances.antigravity.config.binaryPath in T3's settings.json to the
# agy binary mise resolves. It merges into what T3 wrote and leaves the file alone when it can't be safe.
# A stub mise stands in for the real one.
#
#   ./tests/t3-agy-binary-path.sh
set -euo pipefail

# shellcheck disable=SC2046 # under a git hook, GIT_DIR and friends would point the fixture repo here
unset $(git rev-parse --local-env-vars)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

real() { type -aP "$1" | awk '$0 !~ /\/mise\/shims\// && !found {print; found=1}'; } # a mise shim reads the real HOME's config, which the test hides
jq_bin=$(real jq)
chezmoi_bin=$(real chezmoi)
[[ -n "$jq_bin" && -n "$chezmoi_bin" ]] || fail "jq and chezmoi are required"
mkdir -p "$WORK/home/.local/bin" "$WORK/bin"
ln -s "$jq_bin" "$WORK/bin/jq"
ln -s "$chezmoi_bin" "$WORK/bin/chezmoi"
agy="$WORK/agy-install/agy"
mkdir -p "$(dirname "$agy")"
printf '#!/bin/sh\n' >"$agy"
chmod +x "$agy"
mise_stub() { # mise_stub <path agy resolves to, or empty for "not installed">
    printf '#!/bin/sh\n[ "$1 $2" = "which agy" ] && [ -n "%s" ] && echo "%s" || exit 1\n' "$1" "$1" >"$WORK/home/.local/bin/mise"
    chmod +x "$WORK/home/.local/bin/mise"
}
cz() { # cz <chezmoi args>
    printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
    PATH="$WORK/bin:/usr/bin:/bin" HOME="$WORK/home" chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" \
        --persistent-state "$WORK/state.boltdb" --destination "$WORK/home" --no-tty \
        --override-data '{"chezmoi":{"os":"linux","hostname":"orchestra"}}' "$@" </dev/null
}
settings="$WORK/home/.t3/userdata/settings.json"
put() { mkdir -p "$(dirname "$settings")" && printf '%s' "$1" >"$settings"; }
apply() { cz apply --exclude scripts "$settings"; }
bin_path() { jq -r '.providerInstances.antigravity.config.binaryPath' "$settings"; }

base='{
  "favorites": [{"provider": "codex"}],
  "providerInstances": {
    "antigravity": {"driver": "antigravity", "enabled": true, "config": {"authMethod": "oauth-personal", "binaryPath": ""}},
    "codex": {"driver": "codex"}
  }
}
'

mise_stub "$agy"
put "$base"
apply
[[ "$(bin_path)" == "$agy" ]] || fail "binaryPath is $(bin_path), want $agy"
want=$(printf '%s' "$base" | jq --arg p "$agy" '.providerInstances.antigravity.config.binaryPath = $p')
[[ "$(jq . "$settings")" == "$want" ]] || fail "apply changed more than binaryPath"
cp "$settings" "$WORK/applied"
apply
cmp -s "$settings" "$WORK/applied" || fail "a second apply changed the file"

rm "$settings"
apply
[[ ! -e "$settings" ]] || fail "apply created a settings.json T3 hadn't written"

for case in 'not json{' '[]' '{"providerInstances": {"codex": {"driver": "codex"}}}'; do
    put "$case"
    apply
    [[ "$(cat "$settings")" == "$case" ]] || fail "apply rewrote unusable settings: $case"
done

mise_stub ""
put "$base"
apply
cmp -s <(printf '%s' "$base") "$settings" || fail "apply changed settings though mise has no agy"
mise_stub "$WORK/missing/agy"
apply
cmp -s <(printf '%s' "$base") "$settings" || fail "apply pinned a binary that doesn't exist"

echo "PASS"
