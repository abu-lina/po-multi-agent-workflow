#!/usr/bin/env bash
# SessionStart hook: say when the workflow is behind (or ahead of) the template's latest release.
# Changes no file; the weekly sync PR does the update. ls-remote gives up after 5s where `timeout`
# exists, otherwise only on a stalled transfer (http.lowSpeed*).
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

url="${WORKFLOW_TEMPLATE_URL:-https://github.com/abu-lina/po-multi-agent-workflow.git}"
bound=(); command -v timeout >/dev/null 2>&1 && bound=(timeout 5)
# Plain vX.Y.Z tags only, highest last; same rule as release_tags in scripts/sync-workflow.sh.
latest="$(GIT_TERMINAL_PROMPT=0 ${bound[@]+"${bound[@]}"} git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=5 \
  ls-remote --tags --refs "$url" 2>/dev/null \
  | awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/ { split(substr($2, 12), v, "."); print v[1], v[2], v[3] }' \
  | sort -k1,1n -k2,2n -k3,3n | tail -n 1 | tr ' ' .)"
[[ -n "$latest" ]] || exit 0
latest="v$latest"
[[ "$current" == "$latest" ]] && exit 0

highest="$(printf '%s\n' "${current#v}" "${latest#v}" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
if [[ "v$highest" == "$current" ]]; then
  echo "workflow $current is ahead of the template's latest release $latest"
elif [[ -n "$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ]]; then
  echo "workflow sync skipped: dirty checkout"
else
  echo "workflow $current is behind $latest; merge the sync PR or run scripts/sync-workflow.sh"
fi
exit 0
