#!/usr/bin/env bash
# Fail if a test file synced to consumers (SYNC_FILES in scripts/sync-workflow.sh) isn't run by
# scripts/verify (#148). Test files: *.test.sh and scripts/test-*.sh. Usage: check-synced-tests.sh [root]
set -euo pipefail
root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Parse the array, don't source the script: it runs a sync when executed.
files="$(sed -n '/^SYNC_FILES=(/,/^)/p' "$root/scripts/sync-workflow.sh" | sed -n 's/^  \([^ #][^ ]*\)$/\1/p')"
[[ -n "$files" ]] || { echo "check-synced-tests: no SYNC_FILES array in $root/scripts/sync-workflow.sh" >&2; exit 1; }

missing=""
while IFS= read -r f; do
  [[ "$f" == *.test.sh || "$f" == scripts/test-*.sh ]] || continue
  grep -qxF "bash $f" "$root/scripts/verify" || missing="$missing $f"
done <<<"$files"

[[ -z "$missing" ]] || { echo "check-synced-tests: synced test files not run by scripts/verify:$missing" >&2; exit 1; }
