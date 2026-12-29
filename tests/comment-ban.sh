#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
review_workflow="git+https://github.com/supertest-ai/review-workflow.git@2f6c1be70390236cf224b4947eb304a1350f98dd"
vendored=(
  dot_config/fish/completions/colima.fish
  dot_config/fish/completions/fisher.fish
  dot_config/fish/completions/fzf_configure_bindings.fish
  dot_config/fish/conf.d/fzf.fish
  'dot_config/fish/functions/_fzf_*.fish'
  dot_config/fish/functions/fisher.fish
  dot_config/fish/functions/fzf_configure_bindings.fish
  dot_config/fish/functions/humantime.fish
)
edits_rerun_a_disruptive_script=(
  dot_config/pitchfork-jobs/config.toml.tmpl
  run_onchange_after_install-agent-skills.sh.tmpl
  run_onchange_after_install-t3-placement.sh.tmpl
  run_onchange_after_load-colima.sh.tmpl
  run_onchange_after_load-pitchfork.sh.tmpl
  run_onchange_after_macos-defaults.sh.tmpl
)
excluded=("${vendored[@]}" "${edits_rerun_a_disruptive_script[@]}")
uvx -q --python 3.13 --from "$review_workflow" review-workflow comment-ban "${excluded[@]/#/--exclude=}"
echo "✓ no comments outside Constraint: and tool directives"
