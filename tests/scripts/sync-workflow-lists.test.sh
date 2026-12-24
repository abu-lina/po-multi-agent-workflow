#!/usr/bin/env bash
# Tests for uflow #1215: files that synced scripts need at runtime must be in the SYNC_FILES array.
# Run directly: bash tests/scripts/sync-workflow-lists.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYNC="$ROOT/scripts/sync-workflow.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

# Only the real array; header comments and stray lines elsewhere must not count.
array() { sed -n '/^SYNC_FILES=(/,/^)/p' "$SYNC"; }
in_array() { array | grep -qxF "  $1" && echo 1 || echo 0; }

for f in scripts/advisor docs/agents/advisor.md docs/agents/supported-agents.md; do
  check "$f is in the SYNC_FILES array" "$(in_array "$f")"
done

# Every sibling script a synced script runs via "$(dirname "${BASH_SOURCE[0]}")/<name>" must be synced too.
# Only that call style is caught; other ways of locating a sibling (cd, $ROOT/scripts/x) are not.
missing=""
for s in $(array | grep '^  scripts/' | grep -v 'tests/'); do
  [[ -f "$ROOT/$s" ]] || continue
  for ref in $(grep -oE 'dirname "\$\{BASH_SOURCE\[0\]\}"\)/[A-Za-z0-9._-]+' "$ROOT/$s" | sed 's|.*/||'); do
    [[ -f "$ROOT/scripts/$ref" && "$(in_array "scripts/$ref")" == 0 ]] && missing="$missing scripts/$ref"
  done
done
check "every sibling script run by a synced script is synced (missing:${missing:- none})" "$([[ -z "$missing" ]] && echo 1 || echo 0)"

# #113 AC2: every hook script .claude/settings.json runs must be synced, or consumers get a settings
# entry pointing at a missing file. Prints each missing path, one per line.
unsynced_hooks() {
  grep -oE '(\.claude/hooks|scripts/hooks)/[A-Za-z0-9._/-]+\.sh' "$1" | sort -u | while read -r h; do
    [[ "$(in_array "$h")" == 1 ]] || echo "$h"
  done
}
fixture="$(mktemp "${TMPDIR:-/tmp}/settings.XXXXXX")"
printf '{"command": "bash \\"$(git rev-parse --show-toplevel)/.claude/hooks/not-synced-xyz.sh\\""}\n' > "$fixture"
check "AC2 an unsynced hook path in settings.json is reported by name" \
  "$([[ "$(unsynced_hooks "$fixture")" == ".claude/hooks/not-synced-xyz.sh" ]] && echo 1 || echo 0)"
rm -f "$fixture"
missing="$(unsynced_hooks "$ROOT/.claude/settings.json" | tr '\n' ' ')"
check "AC2 every hook path in .claude/settings.json is in SYNC_FILES (missing: ${missing:-none})" \
  "$([[ -z "$missing" ]] && echo 1 || echo 0)"
check "AC2 scripts/verify runs this test" "$(grep -qF 'tests/scripts/sync-workflow-lists.test.sh' "$ROOT/scripts/verify" && echo 1 || echo 0)"

# The script overwrites itself mid-run, so bash must not read a later line from a stale offset.
# (The real run clones from GitHub, so only the shape is testable offline.)
check "last line is 'main \"\$@\"; exit \$?' on one line" \
  "$([[ "$(tail -n 1 "$SYNC")" == 'main "$@"; exit $?' ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
