#!/bin/bash
# Machine-specific config is opt-in by hostname in .chezmoidata.yaml (jobs,
# scratch, vouch). Whatever tkol gets only because it is listed there must reach no
# other machine: not Linux, not an unlisted Mac.
#
#   ./tests/host-gating.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
# Targets chezmoi would manage for <os> <hostname> [extra data].
managed() {
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\"}${3:-}}" \
        managed --include files,scripts,symlinks --exclude encrypted </dev/null | sort
}

# What tkol gets from its host lists: everything that goes when they're emptied.
gated="$(comm -23 <(managed darwin tkol) <(managed darwin tkol ',"jobs":{"tkol":[]},"scratch":{"tkol":[]},"tailscaleKillSwitch":{"hosts":[]}'))"
for anchor in Library/LaunchAgents/co.kirkconsulting.pitchfork.plist .config/pitchfork-jobs/config.toml .local/bin/scratch-volume .local/bin/tart-runners .tart .colima .config/tailscale/kill-switch.mobileconfig tailscale-kill-switch.sh; do
    grep -qx "$anchor" <<<"$gated" || fail "tkol's host lists don't bring $anchor: $gated"
done

for machine in "linux tkol" "linux some-box" "darwin agatas-mac"; do
    # shellcheck disable=SC2086 # two words: os hostname
    leaked="$(comm -12 <(managed $machine) <(printf '%s\n' "$gated"))"
    [ -z "$leaked" ] || fail "$machine gets tkol-only config: $leaked"
done

grep -q '^pitchfork' "$HERE/dot_config/mise/config.toml" && fail "pitchfork is pinned for every machine"

# vouch.hosts: what a listed agent host gets only because it is listed reaches no other machine.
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

# coordInbox: a cockpit gets ~/.local/bin/coord (a link to its coord shim) and, once minCoord is set and the coord
# pin reaches it, [inbox] in coord's config. No other host gets either, and the link never replaces anything else.
# shellcheck disable=SC2016 # a chezmoi template, not shell
for h in $(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ range $h, $a := .coordInbox.hosts }}{{ $h }} {{ end }}' </dev/null); do
    inbox="$(comm -23 <(managed darwin "$h") <(managed darwin "$h" ",\"coordInbox\":{\"hosts\":{\"$h\":{\"target\":\"\"}}}"))"
    [ "$inbox" = ".local/bin/coord" ] || fail "$h's coordInbox entry brings $inbox, not .local/bin/coord"
done
# Every listed coord or vouch host that isn't a cockpit, and two unlisted machines.
# shellcheck disable=SC2016 # a chezmoi template, not shell
others="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ range $h := concat (keys .coord.hosts) .vouch.hosts | uniq }}{{ if not (dig "coordInbox" "hosts" $h "target" "" $) }}linux {{ $h }}
{{ end }}{{ end }}' </dev/null)"
[ -n "$others" ] || fail "found no listed host that isn't a coord inbox cockpit"
while read -r machine; do
    # shellcheck disable=SC2086 # two words: os hostname
    links="$(managed $machine)"
    grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "$machine gets ~/.local/bin/coord"
done < <(printf '%s\n' "$others" "linux some-box" "darwin agatas-mac")

# A cockpit with another name, alias, home, t3 (relative) and shim (absolute), as a Mac whose home is $ALT.
ALT="$WORK/alt-home"
mkdir -p "$ALT/.config/coord" "$ALT/.local/bin"
current="$(chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" execute-template '{{ includeTemplate "coord-pin" . }}' </dev/null)"
IFS=. read -r major minor patch <<<"${current%%+*}"
cz() { # cz <minCoord> <hostname> <chezmoi args>...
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

for min in "" "$major.$minor.$((patch + 1))"; do # unset, or a release newer than the pin
    conf="$(cz "$min" cockpit-a cat "$cfg")"
    grep -Fx '[inbox]' <<<"$conf" >/dev/null && fail "cockpit-a gets [inbox] with minCoord '$min' and coord $current"
done
conf="$(cz "$current" cockpit-a cat "$cfg")"
grep -Fx 'target = "alias-b"' <<<"$conf" >/dev/null || fail "cockpit-a's [inbox] doesn't name its alias: $conf"
grep -Fx "t3_path = \"$ALT/opt/t3\"" <<<"$conf" >/dev/null || fail "cockpit-a's t3_path isn't its t3 under its home: $conf"
conf="$(cz "$current" plain-c cat "$cfg")"
grep -Fx '[inbox]' <<<"$conf" >/dev/null && fail "a coord host that isn't a cockpit gets [inbox]"
[ "$(cz "$current" cockpit-a cat "$link")" = /opt/mise/shims/coord ] || fail "the cockpit's ~/.local/bin/coord doesn't point at its configured shim"

# A cockpit with coord.miseDataDir and no coordShim: its ~/.local/bin/coord runs the coord installed there, through real
# mise, in vouch's clean environment (only HOME and a system PATH). A coord host that isn't a cockpit gets no wrapper.
cockpit_home="$WORK/data-home"
czd() { # czd <hostname> <chezmoi args>...: hosts whose coord.miseDataDir is m/data, with the home at $cockpit_home
    local host="$1"
    shift
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/data.boltdb" \
        --destination "$cockpit_home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"linux\",\"hostname\":\"$host\",\"homeDir\":\"$cockpit_home\"},
            \"coordInbox\":{\"hosts\":{\"cockpit-d\":{\"target\":\"alias-d\"}}},
            \"coord\":{\"hosts\":{\"cockpit-d\":false,\"plain-d\":false},\"miseDataDir\":{\"cockpit-d\":\"m/data\",\"plain-d\":\"m/data\"}}}" \
        "$@" </dev/null
}
wrapper=.local/share/coord/shims/coord
mkdir -p "$cockpit_home/.local/bin" "$cockpit_home/.local/share/coord/shims"
czd plain-d managed --include files | grep -Fx "$wrapper" >/dev/null && fail "a coord host that isn't a cockpit gets $wrapper"
czd cockpit-d apply --include files,symlinks "$cockpit_home/.local/bin/coord" "$cockpit_home/$wrapper"
[ "$(readlink "$cockpit_home/.local/bin/coord")" = "$cockpit_home/$wrapper" ] || fail "the cockpit's ~/.local/bin/coord links $(readlink "$cockpit_home/.local/bin/coord")"
# mise's layout once it installs coord in m/data: the shim is mise itself, and the global config pins the version.
mise_bin="$(command -v mise)" || fail "no mise to run coord's shim with"
mkdir -p "$cockpit_home/m/data/shims" "$cockpit_home/m/data/installs/github-jkp-coord/$current" "$cockpit_home/.config/mise/conf.d"
ln -s "$mise_bin" "$cockpit_home/m/data/shims/coord"
cp "$HERE/dot_config/mise/conf.d/coord.toml" "$cockpit_home/.config/mise/conf.d/"
printf '#!/bin/sh\necho "m/data coord: $*"\n' >"$cockpit_home/m/data/installs/github-jkp-coord/$current/coord"
chmod +x "$cockpit_home/m/data/installs/github-jkp-coord/$current/coord"
out="$(cd / && env -i HOME="$cockpit_home" PATH=/usr/bin:/bin "$cockpit_home/.local/bin/coord" inbox post x 2>&1)" ||
    fail "the cockpit's ~/.local/bin/coord failed in a clean environment: $out"
[ "$out" = "m/data coord: inbox post x" ] || fail "the cockpit's ~/.local/bin/coord in a clean environment ran: $out"

# Never clobber: a file, or a link anywhere but the configured shim, stays unmanaged.
echo mine >"$link"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "chezmoi would replace a file at ~/.local/bin/coord"
rm "$link"
ln -s "$ALT/.local/share/mise/shims/coord" "$link"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null && fail "chezmoi would repoint a ~/.local/bin/coord that isn't its link"
rm "$link"

# Idempotent: applying twice makes the link and config once, then reports nothing to do.
for _ in 1 2; do cz "$current" cockpit-a apply --include files,symlinks "$link" "$cfg"; done
[ "$(readlink "$link")" = /opt/mise/shims/coord ] || fail "apply didn't link ~/.local/bin/coord to the configured shim"
grep -Fx '[inbox]' "$cfg" >/dev/null || fail "apply didn't write [inbox]"
[ -z "$(cz "$current" cockpit-a status --include files,symlinks "$link" "$cfg")" ] || fail "a second apply still has changes"
links="$(cz "$current" cockpit-a managed --include symlinks)"
grep -Fx .local/bin/coord <<<"$links" >/dev/null || fail "chezmoi stops managing its own link"

echo "PASS: tkol-only, vouch-only and coord inbox config reach no other machine"
