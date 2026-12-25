#!/usr/bin/env bash
# SessionStart hook: say when the workflow is behind (or ahead of) the template's latest release.
# Changes no file; the weekly sync PR does the update. `sync-workflow.sh --status` gives up after 5s
# where `timeout` exists, otherwise only on a stalled transfer (http.lowSpeed*).
set -uo pipefail

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
# Lanes don't sync
[[ "$root" == */.worktrees/* ]] && exit 0
# Not a consuming repo (the template itself has no .workflow-version)
[[ -f "$root/scripts/sync-workflow.sh" && -f "$root/.workflow-version" ]] || exit 0

current=""
{ read -r current _ < "$root/.workflow-version"; } 2>/dev/null
# A main pin is deliberate (testing unreleased changes), so don't nag. Anything else non-release: say nothing.
[[ "$current" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 0

# sync-workflow.sh owns the tag comparison; it prints "ahead|behind <latest>" or nothing.
state="" latest=""
read -r state latest < <(cd "$root" && bash scripts/sync-workflow.sh --status 2>/dev/null)

case "$state" in
  ahead) echo "workflow $current is ahead of the template's latest release $latest" ;;
  behind)
    if [[ -n "$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
      echo "workflow $current is behind $latest; sync skipped: dirty checkout"
    else
      echo "workflow $current is behind $latest; merge the sync PR or run scripts/sync-workflow.sh"
    fi ;;
esac
exit 0
