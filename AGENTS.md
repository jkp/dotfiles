## Change pipeline (coord)
1. Work on a branch from a pushed ref. Never commit to the default branch.
2. Verification runs via GitHub CI checks `test` and `test-macos` (run `mise run test` and `mise run test-macos` locally before pushing; `mise run verify` inspects the live host, not branch changes).
3. Before you push, run `mise run review` and fix every P0–P2 finding until it approves. For a stacked PR, run `mise run review --base origin/<base>`.
4. Open the PR with its risk-profile block, then run `coord attest author --pr <n>` and `coord attest review --pr <n>`. After any push that changes the tree, repeat steps 3 and 4.
5. Never gate or merge your own PR. Hand back the PR number and the head SHA, then stop.
6. A different thread gates: `coord gate <n>` must print READY before anyone records a verdict. If it does not, follow the fix line that `coord gate` prints. The gating thread runs `mise run review` itself only when the review attestation is missing or stale.
7. The verdict is `coord verdict record <n> --head <sha> --json -`, judged against `~/.agents/skills/jamie-merge-gate/rules.md`.
8. Merge only with `pull_request_merge` or `gh pr merge <n> --squash --match-head-commit <sha>`. Never `--auto` or `--admin`.
9. CI (`test`, `test-macos`) and `mise run review` are this repository's only evidence commands.
10. If coord says the store is unreachable, stop and report it. Do not work around it.

## Comments
Code has no comments or docstrings. Names, types and structure carry the meaning. The one exception starts with `Constraint:` and names a constraint outside this code that nothing here can enforce. Tool directives stay: lines a tool reads, such as `noqa`, `shellcheck disable` or `go:embed`. Text a program prints or publishes, such as `--help`, lives in code, never in a comment. `tests/comment-ban.sh` enforces this outside the files it lists, so `mise run test-macos` and CI's `test-macos` job fail on a comment.
