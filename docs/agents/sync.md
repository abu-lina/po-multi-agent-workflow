# Workflow sync

Consuming repos pull the workflow from this template's **release tags**, never from `main`. Each consumer gets a weekly sync PR; the owner merges it.

## Release flow (template repo)

1. A batch of PRs merges to `main`.
2. The foreman proposes the next tag and a one-line summary per merged PR. Use `vMAJOR.MINOR.PATCH`: bump MINOR for new behavior, PATCH for fixes, MAJOR when consumers must change something by hand.
3. The owner approves.
4. The owner (or the foreman, once approved) runs:
   ```bash
   gh release create v1.4.0 --target main --title v1.4.0 --notes "<summary>"
   ```

Consumers pick up the new tag on their next weekly run. Until the owner cuts the first release tag, consumers can only sync with `--ref main`.

## In a consumer

- `bash scripts/sync-workflow.sh` syncs the files in `SYNC_FILES` from the latest tag and writes `<tag> <commit-sha>` to `.workflow-version`. At the latest tag it prints `up to date <tag>` and changes nothing. If the tag was moved to another commit, it says so and resyncs.
- Sync never goes backward: when `.workflow-version` is newer than the latest tag it refuses; use `--ref <tag>` to downgrade on purpose.
- Sync refuses a template file that is a symlink or sits under a symlinked directory, and changes nothing.
- `--ref <tag>` pins a tag; `--ref main` takes unreleased changes (for testing only; the hook stays quiet while pinned to `main`). Only plain `vX.Y.Z` tags count as releases. Tags older than this sync scheme lack files in `SYNC_FILES`, so sync refuses them and changes nothing.
- `--init` (first setup) also copies the init-only files, including `.github/workflows/sync-workflow.yml` from `templates/sync-workflow.yml`.
- The session-start hook changes no file. When a newer tag exists it prints `workflow <v> is behind <latest>; ...` in a clean checkout and `workflow sync skipped: dirty checkout` in a dirty one. It says `ahead` when the consumer is newer than the latest tag. Its `git ls-remote` runs under `timeout 5` where `timeout` exists.

## `.workflow-ignore`

A consumer that keeps its own copy of a synced file lists it in `.workflow-ignore`, one path per line, `#` for comments:

```
# our own hook registration
.claude/settings.json
```

Sync prints `skipping <file> (.workflow-ignore)` and leaves that file alone. Every entry must be a path in `SYNC_FILES` with no `..`; otherwise sync refuses with an error and changes nothing.

## Weekly sync PR

`.github/workflows/sync-workflow.yml` runs every Monday (or by hand with `workflow_dispatch`). When a newer tag changes files, it opens one PR, "sync workflow from template <tag>", on branch `chore/workflow-sync`, listing the changed files and flagging any `.claude/settings.json` change. Later runs update the same PR. When the consumer is already at the latest tag, no PR opens.

- **Repo setting:** enable Settings → Actions → General → "Allow GitHub Actions to create and approve pull requests". It's off by default, and the workflow can't open the PR without it.
- **No secrets:** the workflow uses only `GITHUB_TOKEN` with `contents: write` and `pull-requests: write`.
- **Sync PRs run no CI:** PRs opened with `GITHUB_TOKEN` don't trigger other workflows, so the PR shows no CI checks. Check out the branch and run `bash scripts/verify` before merging. A required status check on the default branch blocks the sync PR. To run CI, close and reopen the PR yourself; the reopen event comes from you, not `GITHUB_TOKEN`. Don't push hand-edited fixes to `chore/workflow-sync`: the next weekly run rebuilds the branch and drops them. To move the PR to another tag before then, resync it from a lane (next bullet).
- The workflow always checks out the default branch, even when dispatched from another branch, and pushes `chore/workflow-sync` with `--force-with-lease`.
- **Updating an open sync PR branch from a lane:** sync refuses to run in a `.worktrees/` folder unless you pass `--worktree`; the session-start hook never passes it. The branch's own `scripts/sync-workflow.sh` is older than the tag you want, so clone the template at that tag and run its `scripts/sync-workflow.sh --worktree` from the lane worktree:
  ```bash
  tag=vX.Y.Z   # the release the sync PR should carry
  tpl="$(mktemp -d)"
  git clone --depth 1 --branch "$tag" https://github.com/abu-lina/po-multi-agent-workflow.git "$tpl"
  bash "$tpl/scripts/sync-workflow.sh" --worktree --ref "$tag"
  rm -rf "$tpl"
  ```
  It syncs that worktree only. Commit by explicit path and push the branch. The next weekly run rebuilds `chore/workflow-sync` from the latest tag, which replaces the manual update.
- **`.github/workflows` changes need a manual PR:** `GITHUB_TOKEN` can't change files under `.github/workflows/`, so sync never touches them. When `templates/sync-workflow.yml` changes, copy it into each consumer by hand in a normal PR.
- `AGENTS.md` and `scripts/verify` are init-only and project-specific; sync never updates them. Port template changes to them by hand.
