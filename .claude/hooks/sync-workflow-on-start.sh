#!/usr/bin/env bash
# SessionStart hook: say when the workflow is behind the template's latest release.
# Changes no file and never blocks session start; the weekly sync PR does the update.
set -uo pipefail

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
# Lanes don't sync
[[ "$root" == */.worktrees/* ]] && exit 0
# Not a consuming repo (the template itself has no .workflow-version)
[[ -f "$root/scripts/sync-workflow.sh" && -f "$root/.workflow-version" ]] || exit 0

if [[ -n "$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
  echo "workflow sync skipped: dirty checkout"
  exit 0
fi

url="${WORKFLOW_TEMPLATE_URL:-https://github.com/abu-lina/po-multi-agent-workflow.git}"
latest="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags --refs --sort=-v:refname "$url" 2>/dev/null | head -n 1 | sed 's|.*refs/tags/||' | tr -dc '[:alnum:]._/-' | head -c 64)"
[[ -n "$latest" ]] || exit 0
current="$(tr -dc '[:alnum:]._/-' < "$root/.workflow-version" 2>/dev/null | head -c 64)"

[[ "$current" == "$latest" ]] || echo "workflow $current is behind $latest; merge the sync PR or run scripts/sync-workflow.sh"
exit 0
