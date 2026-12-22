#!/usr/bin/env bash
# Tests for uflow #1215: files that synced scripts need at runtime must be in the sync lists.
# Run directly: bash tests/scripts/sync-workflow-lists.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$ROOT/scripts/sync-workflow.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

in_code_list() { grep -qxF "  $1" "$SYNC" && echo 1 || echo 0; }
in_header() { grep -qxF "#   $1" "$SYNC" && echo 1 || echo 0; }

for f in scripts/advisor docs/agents/advisor.md; do
  check "$f is in the SYNC_FILES list" "$(in_code_list "$f")"
  check "$f is in the header comment" "$(in_header "$f")"
done

check "scripts/advisor is executable in git" \
  "$(git -C "$ROOT" ls-files -s scripts/advisor | grep -q '^100755' && echo 1 || echo 0)"

# Every sibling script a synced script runs via "$(dirname "${BASH_SOURCE[0]}")/<name>" must be synced too.
missing=""
for s in $(sed -n '/^SYNC_FILES=(/,/^)/p' "$SYNC" | grep '^  scripts/' | grep -v 'tests/'); do
  [[ -f "$ROOT/$s" ]] || continue
  for ref in $(grep -oE 'dirname "\$\{BASH_SOURCE\[0\]\}"\)/[A-Za-z0-9._-]+' "$ROOT/$s" | sed 's|.*/||'); do
    [[ -f "$ROOT/scripts/$ref" && "$(in_code_list "scripts/$ref")" == 0 ]] && missing="$missing scripts/$ref"
  done
done
check "every sibling script run by a synced script is synced (missing:${missing:- none})" "$([[ -z "$missing" ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
