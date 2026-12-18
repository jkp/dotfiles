# Placement on a host without the repo

`needsClone: true` (`target.projectId` null) means the host lacks the
repo. That is setup, not a failed attempt: do it without asking Jamie,
all on `target.environmentId`:

1. If `t3_project_list` already shows a project whose
   `repositoryIdentity.canonicalKey` is `clone.repository` (placement can
   lag), use it.
2. `t3_project_clone` (`clone.remoteUrl`, `path = clone.destinationPath`).
   Any failure other than a non-empty `path` stops setup: report it.
3. `t3_project_create` (`workspaceRoot: path`, `title: clone.title`) once;
   if it says the folder is already registered, take that project.
4. If the clone refused a non-empty `path`, check the project's
   `repositoryIdentity.canonicalKey` (`t3_project_read` if create's reply
   lacks it). If it is not `clone.repository` (same-named repos of other
   owners collide on `path`) or is null, `t3_project_delete` it only if
   step 3 just created it (the folder stays), then redo steps 2–4 with
   `path` = `<path>-<owner>`.
5. `delegate_task` with that `projectId` on that `environmentId`.
