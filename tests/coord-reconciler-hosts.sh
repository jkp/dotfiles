#!/bin/bash
# coord-reconciler runs on every coord host with a store: Linux under a user systemd unit, tkol as a
# pitchfork job, both at the coord pin.
#
#   ./tests/coord-reconciler-hosts.sh
# shellcheck disable=SC2016 # chezmoi templates are single-quoted
set -euo pipefail

# shellcheck disable=SC2046 # under a git hook, GIT_DIR and friends would point chezmoi elsewhere
unset $(git rev-parse --local-env-vars)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

printf '[warnings]\n    configFileTemplateHasChanged = false\n' >"$WORK/chezmoi.toml"
mkdir "$WORK/home"
cz() { # cz <os> <hostname> [extra data JSON] -- <chezmoi args>
    local os="$1" host="$2" extra=""
    shift 2
    [ "$1" = -- ] || { extra=",$1"; shift; }
    shift
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty \
        --override-data "{\"chezmoi\":{\"os\":\"$os\",\"hostname\":\"$host\"}$extra}" "$@" </dev/null
}
unit=.config/systemd/user/coord-reconciler.service
script=coord-reconciler.sh
starts() { [ -n "$(cz "$@" -- execute-template "$(cat "$HERE/run_onchange_after_$script.tmpl")")" ]; }

# Each Linux store host runs the same binary tkol's pitchfork job does.
want="$(cz darwin tkol -- execute-template "$(cat "$HERE/dot_config/pitchfork-jobs/config.toml.tmpl")" |
    grep -A1 '^\[daemons\.coord-reconciler\]' | sed -n 's/^run = "\(.*\)"$/\1/p')"
[ -n "$want" ] || fail "tkol has no coord-reconciler job"
home="$(cz linux none -- execute-template '{{ .chezmoi.homeDir }}')"
hosts="$(cz linux none -- execute-template '{{ range $h, $store := .coord.hosts }}{{ if $store }}{{ $h }} {{ end }}{{ end }}')"
for h in $hosts; do
    [ "$h" = tkol ] && continue
    starts linux "$h" || fail "linux $h doesn't start coord-reconciler"
    run="$(cz linux "$h" -- cat "$WORK/home/$unit" | sed -n 's/^ExecStart=//p')"
    [ "${run/\%h/$home}" = "$want" ] || fail "$h runs '$run', not tkol's '$want'"
done
nostore='"coord":{"hosts":{"orchestra":false}}'
for machine in "darwin tkol" "linux some-box"; do
    # shellcheck disable=SC2086 # two words: os hostname
    if cz $machine -- managed --include files | grep -qx "$unit" || starts $machine; then fail "$machine gets coord-reconciler's unit"; fi
done
if cz linux orchestra "$nostore" -- managed --include files | grep -qx "$unit" || starts linux orchestra "$nostore"; then
    fail "a coord host without a store gets coord-reconciler's unit"
fi
echo "PASS: coord-reconciler runs the pinned coord on every Linux coord host with a store, and nowhere else"

# coord.miseDataDir: both services run that install, with its shims first on PATH and MISE_DATA_DIR set, as the
# service manager starts them in a synthetic home. A decoy install and gh at mise's default prove neither stands in.
alt="$WORK/alt-home"
pin="$(cz linux none -- execute-template '{{ includeTemplate "coord-pin" . }}')"
cza() { # cza <os> <hostname> <miseDataDir> <template>: the template rendered with the home at $alt and that setting
    chezmoi --source "$HERE" --config "$WORK/chezmoi.toml" --persistent-state "$WORK/state.boltdb" \
        --destination "$WORK/home" --no-tty --override-data \
        "{\"chezmoi\":{\"os\":\"$1\",\"hostname\":\"$2\",\"homeDir\":\"$alt\"},\"coord\":{\"miseDataDir\":{\"$2\":\"$3\"}}}" \
        execute-template "$(cat "$HERE/$4")" </dev/null
}
# started <env assignments...> -- <command>: what the service runs, which gh it finds, and its MISE_DATA_DIR
started() {
    local env=()
    while [ "$1" != -- ]; do env+=("$1"); shift; done
    shift
    env -i HOME="$alt" "${env[@]}" sh -c "$1; gh; echo \"data:\$MISE_DATA_DIR\""
}
for setting in "$WORK/alt-data" alt/mise; do
    data="$setting"
    [ "${setting#/}" != "$setting" ] || data="$alt/$setting"
    rm -rf "$alt" "$WORK/alt-data"
    for d in "$data" "$alt/.local/share/mise"; do
        tag=decoy
        [ "$d" = "$data" ] && tag=alt
        mkdir -p "$d/installs/github-jkp-coord/$pin" "$d/shims"
        printf '#!/bin/sh\necho "%s:$*"\n' "$tag" >"$d/installs/github-jkp-coord/$pin/coord"
        printf '#!/bin/sh\necho %s-gh\n' "$tag" >"$d/shims/gh"
        chmod +x "$d/installs/github-jkp-coord/$pin/coord" "$d/shims/gh"
    done
    want="$(printf 'alt:reconcile\nalt-gh\ndata:%s' "$data")"
    for h in $hosts; do
        [ "$h" = tkol ] && continue
        cza linux "$h" "$setting" dot_config/systemd/user/coord-reconciler.service.tmpl >"$WORK/unit"
        envs=()
        while IFS= read -r e; do envs+=("${e//%h/$alt}"); done < <(sed -n 's/^Environment=//p' "$WORK/unit")
        run="$(sed -n 's/^ExecStart=//p' "$WORK/unit")"
        got="$(started "${envs[@]}" -- "${run//%h/$alt}")"
        [ "$got" = "$want" ] || fail "$h's unit with coord.miseDataDir $setting started: $got"
    done
    # tkol: the job's env over the supervisor's (the launch agent's EnvironmentVariables).
    cza darwin tkol "$setting" dot_config/pitchfork-jobs/config.toml.tmpl >"$WORK/jobs.toml"
    cza darwin tkol "$setting" private_Library/private_LaunchAgents/co.kirkconsulting.pitchfork.plist.tmpl >"$WORK/agent.plist"
    envs=()
    while IFS= read -r e; do envs+=("$e"); done < <(python3 - "$WORK/agent.plist" "$WORK/jobs.toml" <<'PY'
import plistlib, sys, tomllib
env = dict(plistlib.load(open(sys.argv[1], 'rb'))['EnvironmentVariables'])
job = tomllib.load(open(sys.argv[2], 'rb'))['daemons']['coord-reconciler']
env.update(job.get('env', {}))
print('\n'.join(f'{k}={v}' for k, v in env.items()))
print('--')
print(job['run'])
PY
    )
    got="$(started "${envs[@]}")"
    [ "$got" = "$want" ] || fail "tkol's coord-reconciler job with coord.miseDataDir $setting started: $got"
done
echo "PASS: coord.miseDataDir moves both coord-reconciler services to that install, its shims and MISE_DATA_DIR"
