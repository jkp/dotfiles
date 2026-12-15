#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
export HOME="$(cd "$fixture" && pwd -P)"
unset $(git rev-parse --local-env-vars)
scratch="$HOME/.t3/scratch"
mkdir -p "$HOME/.t3/userdata"
db="$HOME/.t3/userdata/statev2.sqlite"
sqlite3 "$db" <<'SQL'
CREATE TABLE orchestration_v2_projection_threads (thread_id, project_id, archived_at, deleted_at, payload_json);
CREATE TABLE orchestration_v2_projection_runs (thread_id, status, provider);
CREATE TABLE projection_projects (project_id, workspace_root);
SQL
for name in old active fresh tracked extra unknown; do
  repo="$scratch/$name/project"
  mkdir -p "$repo/target/debug"
  git -C "$repo" init -q
  printf '/target/\n' > "$repo/.gitignore"
  touch "$repo/Cargo.toml" "$repo/target/debug/artifact"
  printf 'Signature: 8a477f597d28d172789f06886806bc55\n' > "$repo/target/CACHEDIR.TAG"
  find "$repo/target" -exec touch -t 200001010000 {} +
  if [ "$name" != unknown ]; then
    sqlite3 "$db" "INSERT INTO orchestration_v2_projection_threads VALUES ('$name', NULL, NULL, NULL, json_object('worktreePath', '$scratch/$name', 'settledAt', '2000-01-01'));"
  fi
done
sqlite3 "$db" "INSERT INTO orchestration_v2_projection_runs VALUES ('active', 'running', 'codex');"
touch "$scratch/fresh/project/target/debug/artifact"
printf 'keep me\n' > "$scratch/extra/project/target/notes.txt"
touch -t 200001010000 "$scratch/extra/project/target/notes.txt" "$scratch/extra/project/target"
git -C "$scratch/tracked/project" add -f target/debug/artifact
clean() { cd /; python3 "$here/dot_local/bin/executable_cargo-scratch-clean" "$@"; }
output="$(clean)"
[[ "$output" == *"Would remove $scratch/old/project/target"* ]]
test -d "$scratch/old/project/target"
clean --execute >/dev/null
test ! -e "$scratch/old/project/target"
for name in active fresh tracked extra unknown; do test -f "$scratch/$name/project/target/debug/artifact"; done
test -f "$scratch/old/project/Cargo.toml"

provider="$HOME/.t3/userdata/providers/antigravity/profile/antigravity-acp/brain/session/scratch/project"
mkdir -p "$provider/target/debug"
printf 'target\n' > "$provider/.gitignore"
touch "$provider/Cargo.toml" "$provider/target/debug/artifact"
printf 'Signature: 8a477f597d28d172789f06886806bc55\n' > "$provider/target/CACHEDIR.TAG"
find "$provider/target" -exec touch -t 200001010000 {} +
sqlite3 "$db" "INSERT INTO orchestration_v2_projection_runs VALUES ('provider', 'running', 'antigravity');"
clean --execute >/dev/null
test -f "$provider/target/debug/artifact"
sqlite3 "$db" "UPDATE orchestration_v2_projection_runs SET status = 'completed' WHERE thread_id = 'provider';"
clean --execute >/dev/null
test ! -e "$provider/target"
test -f "$provider/Cargo.toml"
