#!/bin/bash
# .chezmoi.toml.tmpl: macOS gets age encryption (spotify-ctl is encrypted);
# Linux gets none and skips **/*.age via .chezmoiignore so plain apply/update work.
#
#   ./tests/chezmoi-config.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

[[ -f "$HERE/.chezmoi.toml.tmpl" ]] || fail ".chezmoi.toml.tmpl is missing"
render() {
    chezmoi --source "$HERE" --config "$WORK/none.toml" execute-template --init \
        --override-data "{\"chezmoi\":{\"os\":\"$1\"}}" < "$HERE/.chezmoi.toml.tmpl"
}

darwin="$(render darwin)"
grep -qx 'encryption = "age"' <<<"$darwin" || fail "darwin config doesn't set age encryption: $darwin"
grep -qx '[[:space:]]*\[age\]' <<<"$darwin" || fail "darwin config has no [age] table: $darwin"
grep -qx '[[:space:]]*identity = "~/.config/chezmoi/key.txt"' <<<"$darwin" || fail "darwin config has the wrong identity: $darwin"
grep -qx '[[:space:]]*recipient = "age1d2vlx4j2n8lfg589vtacxltl2z5u8s0tg9xvrrcjmvxdsatuvsvqt0wjxq"' <<<"$darwin" ||
    fail "darwin config has the wrong recipient: $darwin"
echo "PASS: darwin config sets age encryption, identity and recipient"

linux="$(render linux)"
grep -qE 'encryption|age' <<<"$linux" && fail "linux config mentions encryption: $linux"
echo "PASS: linux config has no encryption"

# With that config, plain status, diff, and apply --dry-run skip encrypted files instead of failing.
{ render linux; printf '[warnings]\n    configFileTemplateHasChanged = false\n'; } > "$WORK/linux.toml"
mkdir -p "$WORK/home"
for cmd in status diff "apply --dry-run"; do
    # shellcheck disable=SC2086 # "apply --dry-run" splits into two args
    out="$(chezmoi --source "$HERE" --config "$WORK/linux.toml" --destination "$WORK/home" \
        --persistent-state "$WORK/state.boltdb" --override-data '{"chezmoi":{"os":"linux"}}' \
        $cmd </dev/null 2>&1)" || fail "linux chezmoi $cmd fails: $out"
    grep -q 'no encryption' <<<"$out" && fail "linux chezmoi $cmd touched encrypted files: $out"
done
echo "PASS: linux status, diff, and apply --dry-run skip encrypted files"

# An apply from a caller with a loose umask (agent shells run 0002) writes the modes a 022 one does,
# so the next apply finds nothing changed behind its back.
mkdir -p "$WORK/umask-src/dot_config/systemd/user"
echo x > "$WORK/umask-src/dot_config/systemd/user/x.service"
for os in darwin linux; do
    render "$os" > "$WORK/$os.toml"; mkdir -p "$WORK/umask-$os"
    out="$( (umask 0002; chezmoi --source "$WORK/umask-src" --config "$WORK/$os.toml" --destination "$WORK/umask-$os" \
        --persistent-state "$WORK/umask-$os.boltdb" apply --no-tty </dev/null 2>&1) )" || fail "$os apply failed: $out"
    got="$(stat -c %a "$WORK/umask-$os/.config/systemd/user" 2>/dev/null || stat -f %Lp "$WORK/umask-$os/.config/systemd/user")"
    [[ "$got" == 755 ]] || fail "$os config let a 0002 umask make a directory $got"
done
echo "PASS: applies write the same modes whatever the caller's umask"

# kanata.mode: explicit KANATA_MODE wins, then stored data, then "always" for a
# machine that already has the always-on daemon (tkol), else prompt (TTY, default always) or,
# with no terminal to choose in, the safe "active-user".
# chezmoi 2.68 simulates stdinIsATTY from --stdinisatty while 2.73 reads the
# real stdin, so set both: script's pty or /dev/null, plus the matching flag.
mode() { # mode <expected> tty|notty [env...] -- [execute-template args...]
    local want="$1" how="$2" got; shift 2
    local envs=(); while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
    local cmd=(env ${envs[@]+"${envs[@]}"} chezmoi --source "$HERE" execute-template --init
        --override-data '{"chezmoi":{"os":"darwin"},"kanataPlist":"'"$WORK"'/no.plist"}' "$@"
        --stdinisatty="$([[ "$how" == tty ]] && echo true || echo false)" "$(cat "$HERE/.chezmoi.toml.tmpl")")
    [[ "$how" == tty ]] && cmd=(script -q /dev/null "${cmd[@]}")
    got="$("${cmd[@]}" < /dev/null | tr -d '\r')" || fail "render failed for $want: $got"
    grep -qx "[[:space:]]*mode = \"$want\"" <<<"$got" || fail "expected kanata mode $want ($how), got: $got"
}
mode active-user notty -- --config "$WORK/none.toml"
echo "PASS: kanata mode defaults to active-user without a TTY"
mode always tty -- --config "$WORK/none.toml"
echo "PASS: the kanata mode prompt defaults to always"
mode active-user tty -- --config "$WORK/none.toml" --promptChoice "Kanata mode=active-user"
echo "PASS: kanata mode is prompted for with a TTY"
mode active-user notty KANATA_MODE=active-user -- --config "$WORK/none.toml"
echo "PASS: KANATA_MODE sets the mode without a TTY"
printf '[data.kanata]\n    mode = "off"\n' > "$WORK/off.toml"
mode off tty -- --config "$WORK/off.toml"
printf '[data.kanata]\n    mode = "always"\n' > "$WORK/always.toml"
mode always notty -- --config "$WORK/always.toml"
echo "PASS: a stored kanata mode is kept without prompting"
mode active-user tty KANATA_MODE=active-user -- --config "$WORK/off.toml"
echo "PASS: KANATA_MODE overrides a stored mode"
touch "$WORK/no.plist"
mode always tty -- --config "$WORK/none.toml"
mode always notty -- --config "$WORK/none.toml"
echo "PASS: an existing always-on daemon means always, without prompting"
KANATA_MODE=bogus chezmoi --source "$HERE" --config "$WORK/none.toml" execute-template --init \
    --override-data '{"chezmoi":{"os":"darwin"}}' < "$HERE/.chezmoi.toml.tmpl" >/dev/null 2>&1 &&
    fail "an unknown kanata mode rendered"
echo "PASS: an unknown kanata mode fails"
grep -q kanata <<<"$linux" && fail "linux config sets a kanata mode: $linux"
echo "PASS: linux config has no kanata mode"
