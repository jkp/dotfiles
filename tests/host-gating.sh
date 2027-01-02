#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
managed() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}${3:-}}" \
        managed --include files,scripts,symlinks --exclude encrypted </dev/null | sort
}

gated="$(comm -23 <(managed darwin tkol) <(managed darwin tkol ',"jobs":{"tkol":[]},"scratch":{"tkol":[]},"orbstack":{"tkol":null},"tailscaleKillSwitch":{"hosts":[]}'))"
for anchor in Library/LaunchAgents/co.kirkconsulting.pitchfork.plist .config/pitchfork-jobs/config.toml .local/bin/scratch-volume .local/bin/tart-runners .tart configure-orbstack.sh .config/tailscale/kill-switch.mobileconfig tailscale-kill-switch.sh; do
    grep -qx "$anchor" <<<"$gated" || fail "tkol's host lists don't bring $anchor: $gated"
done

for machine in "linux tkol" "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    leaked="$(comm -12 <(managed $machine) <(printf '%s\n' "$gated"))"
    [ -z "$leaked" ] || fail "$machine gets tkol-only config: $leaked"
done

grep -q '^pitchfork' "$HERE/dot_config/mise/config.toml" && fail "pitchfork is pinned for every machine"

for h in $(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ .vouch.hosts | join " " }}' </dev/null); do
    vouch="$(comm -23 <(managed linux "$h") <(managed linux "$h" ',"vouch":{"hosts":[]}'))"
    for anchor in .config/mise/conf.d/vouch.toml .agents/skills/vouch-access/SKILL.md .claude/skills/vouch-access; do
        grep -qx "$anchor" <<<"$vouch" || fail "$h's vouch.hosts entry doesn't bring $anchor: $vouch"
    done
    for machine in "darwin tkol" "linux some-box"; do
        # shellcheck disable=SC2086 # two words: os hostname
        leaked="$(comm -12 <(managed $machine) <(printf '%s\n' "$vouch"))"
        [ -z "$leaked" ] || fail "$machine gets vouch-only config: $leaked"
    done
done

if managed darwin tkol | grep -Fx 'enable-tart-runners-softnet.sh' >/dev/null; then
    fail "chezmoi still manages Softnet privilege setup"
fi

# shellcheck disable=SC2016 # a chezmoi template, not shell
for h in $(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ range $h, $a := .coordInbox.hosts }}{{ $h }} {{ end }}' </dev/null); do
    inbox="$(comm -23 <(managed darwin "$h") <(managed darwin "$h" ",\"coordInbox\":{\"hosts\":{\"$h\":{\"target\":\"\"}}}"))"
    [ "$inbox" = ".local/bin/coord" ] || fail "$h's coordInbox entry brings $inbox, not .local/bin/coord"
done
# shellcheck disable=SC2016 # a chezmoi template, not shell
others="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ range $h := concat (keys .coord.hosts) .vouch.hosts | uniq }}{{ if not (dig "coordInbox" "hosts" $h "target" "" $) }}linux {{ $h }}
{{ end }}{{ end }}' </dev/null)"
[ -n "$others" ] || fail "found no listed host that isn't a coord inbox cockpit"
while read -r machine; do
    # shellcheck disable=SC2086 # two words: os hostname
    links="$(managed $machine)"
    grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "$machine gets ~/.local/bin/coord"
done < <(printf '%s\n' "$others" "linux some-box" "darwin agatas-mac")

ALT="$WORK/alt-home"
mkdir -p "$ALT/.config/coord" "$ALT/.local/bin"
current="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ includeTemplate "coord-pin" . }}' </dev/null)"
IFS=. read -r major minor patch <<<"${current%%+*}"
cz() {
    local min="$1" host="$2"
    shift 2
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/alt.boltdb" \
        --destination "$ALT" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"darwin\",\"hostname\":\"$host\",\"homeDir\":\"$ALT\"},
            \"coordInbox\":{\"minCoord\":\"$min\",\"hosts\":{\"cockpit-a\":{\"target\":\"alias-b\",\"t3\":\"opt/t3\",\"coordShim\":\"/opt/mise/shims/coord\"}}},
            \"coord\":{\"hosts\":{\"cockpit-a\":false,\"plain-c\":false}}}" "$@" </dev/null
}
link="$ALT/.local/bin/coord"
cfg="$ALT/.config/coord/config.toml"

for min in "" "$major.$minor.$((patch + 1))"; do
    conf="$(cz "$min" cockpit-a cat "$cfg")"
    grep -Fx '[inbox]' <<<"$conf" >/dev/null && fail "cockpit-a gets [inbox] with minCoord '$min' and coord $current"
done
conf="$(cz "$current" cockpit-a cat "$cfg")"
grep -Fx 'target = "alias-b"' <<<"$conf" >/dev/null || fail "cockpit-a's [inbox] doesn't name its alias: $conf"
grep -Fx "t3_path = \"$ALT/opt/t3\"" <<<"$conf" >/dev/null || fail "cockpit-a's t3_path isn't its t3 under its home: $conf"
conf="$(cz "$current" plain-c cat "$cfg")"
grep -Fx '[inbox]' <<<"$conf" >/dev/null && fail "a coord host that isn't a cockpit gets [inbox]"
[ "$(cz "$current" cockpit-a cat "$link")" = /opt/mise/shims/coord ] || fail "the cockpit's ~/.local/bin/coord doesn't point at its configured shim"

wrapper=.local/share/coord/shims/coord
chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --destination "$WORK/plain-home" --no-tty --override-data \
    '{"chezmoi":{"os":"linux","hostname":"plain-d"},"coord":{"hosts":{"plain-d":false},"miseDataDir":{"plain-d":"m/data"}}}' \
    managed --include files </dev/null | grep -Fx "$wrapper" >/dev/null && fail "a coord host that isn't a cockpit gets $wrapper"

src="$WORK/cockpit-src"
home="$WORK/cockpit-home"
mkdir -p "$src/dot_config/mise/conf.d" "$src/dot_local/bin" "$src/dot_local/share/coord/shims" "$home/.local/bin" \
    "$home/.config/coord"
cp -R "$HERE/.chezmoidata.yaml" "$HERE/.chezmoiignore" "$HERE/.chezmoitemplates" \
    "$HERE/run_onchange_before_20-install-coord.sh.tmpl" "$src/"
cp "$HERE/dot_config/mise/conf.d/coord.toml" "$src/dot_config/mise/conf.d/"
cp "$HERE/dot_local/bin/symlink_coord.tmpl" "$src/dot_local/bin/"
cp "$HERE/dot_local/share/coord/shims/executable_coord.tmpl" "$src/dot_local/share/coord/shims/"
: >"$home/.config/coord/config.toml"
mise_bin="$(command -v mise)" || fail "no mise to run coord's shim with"
{
    printf '#!/bin/sh\nmise_bin=%q\n' "$mise_bin"
    cat <<'SH'
[ "$1" = install ] || exit 0
d="${MISE_DATA_DIR:-$HOME/.local/share/mise}"
mkdir -p "$d/installs/github-jkp-coord/${3#*@}" "$d/shims"
printf '#!/bin/sh\necho "$0 $*"\n' >"$d/installs/github-jkp-coord/${3#*@}/coord"
chmod +x "$d/installs/github-jkp-coord/${3#*@}/coord"
ln -sf "$mise_bin" "$d/shims/coord"
SH
} >"$home/.local/bin/mise"
chmod +x "$home/.local/bin/mise"
cockpit_apply() {
    local over="{\"chezmoi\":{\"hostname\":\"cockpit-e\",\"homeDir\":\"$home\"},\"coordInbox\":{\"hosts\":{\"cockpit-e\":{\"target\":\"alias-e\"}}},\"coord\":{\"hosts\":{\"cockpit-e\":false}"
    [ -z "$1" ] || over="$over,\"miseDataDir\":{\"cockpit-e\":\"$1\"}"
    env -u MISE_DATA_DIR -u XDG_DATA_HOME HOME="$home" chezmoi --source "$src" --config "$WORK/chezmoi.toml" \
        --persistent-state "$WORK/cockpit.boltdb" --destination "$home" --no-tty --force --override-data "$over}}" apply \
        </dev/null >"$WORK/cockpit.out" 2>&1 || fail "the cockpit's apply with coord.miseDataDir '$1' failed: $(cat "$WORK/cockpit.out")"
}
expect_link() {
    local out
    [ "$(readlink "$home/.local/bin/coord")" = "$1" ] || fail "the cockpit's link points at $(readlink "$home/.local/bin/coord"), not $1"
    out="$(cd / && env -i HOME="$home" PATH=/usr/bin:/bin "$home/.local/bin/coord" inbox post x 2>&1)" ||
        fail "the cockpit's link failed in a clean environment: $out"
    [ "$out" = "$2/installs/github-jkp-coord/$current/coord inbox post x" ] ||
        fail "the cockpit's link in a clean environment ran '$out', not $2's coord"
}
cockpit_apply ""
expect_link "$home/.local/share/mise/shims/coord" "$home/.local/share/mise"
rm -rf "$home/.local/share/mise"
cockpit_apply m/data
expect_link "$home/$wrapper" "$home/m/data"
rm -rf "$home/m/data"
cockpit_apply ""
expect_link "$home/.local/share/mise/shims/coord" "$home/.local/share/mise"
ln -sfn /opt/elsewhere/coord "$home/.local/bin/coord"
cockpit_apply m/data
[ "$(readlink "$home/.local/bin/coord")" = /opt/elsewhere/coord ] || fail "an apply repointed a foreign ~/.local/bin/coord"
rm "$home/.local/bin/coord" && echo mine >"$home/.local/bin/coord"
cockpit_apply ""
[ "$(cat "$home/.local/bin/coord")" = mine ] || fail "an apply replaced a file at ~/.local/bin/coord"

echo mine >"$link"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "chezmoi would replace a file at ~/.local/bin/coord"
rm "$link"
ln -s "$ALT/.local/share/mise/shims/coord" "$link"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "chezmoi would repoint a ~/.local/bin/coord that isn't its link"
rm "$link"

for _ in 1 2; do cz "$current" cockpit-a apply --include files,symlinks "$link" "$cfg"; done
[ "$(readlink "$link")" = /opt/mise/shims/coord ] || fail "apply didn't link ~/.local/bin/coord to the configured shim"
grep -Fx '[inbox]' "$cfg" >/dev/null || fail "apply didn't write [inbox]"
[ -z "$(cz "$current" cockpit-a status --include files,symlinks "$link" "$cfg")" ] || fail "a second apply still has changes"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null || fail "chezmoi stops managing its own link"

echo "PASS: tkol-only, vouch-only and coord inbox config reach no other machine"
