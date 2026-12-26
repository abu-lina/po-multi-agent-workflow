#!/usr/bin/env bash
# Tests for #148: every test file synced to consumers must run in scripts/verify.
# Run directly: bash tests/scripts/synced-tests-in-verify.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHECK="$ROOT/scripts/check-synced-tests.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

check "AC2 scripts/verify runs scripts/hooks/tests/tool-paths-gates.test.sh" \
  "$(grep -qxF 'bash scripts/hooks/tests/tool-paths-gates.test.sh' "$ROOT/scripts/verify" && echo 1 || echo 0)"
check "AC3 scripts/verify runs the synced-tests check" \
  "$(grep -qxF 'bash scripts/check-synced-tests.sh' "$ROOT/scripts/verify" && echo 1 || echo 0)"

# Fixture repo: two synced test files, verify runs only one; a commented-out run doesn't count.
fx="$(mktemp -d "${TMPDIR:-/tmp}/synced-tests.XXXXXX")"
trap 'rm -rf "$fx"' EXIT
mkdir -p "$fx/scripts"
cat > "$fx/scripts/sync-workflow.sh" <<'EOF'
# scripts/test-in-a-comment.sh
SYNC_FILES=(
  docs/x.md
  scripts/test-ran.sh
  scripts/hooks/tests/missed.test.sh
	"tests/tabbed.test.sh"  # quoted, tab indent, comment
)
EOF
printf 'bash scripts/test-ran.sh\n# bash scripts/hooks/tests/missed.test.sh\n' > "$fx/scripts/verify"
OUT="$(bash "$CHECK" "$fx" 2>&1)"; RC=$?
check "AC3 an unrun synced test fails the check and names the file (rc=$RC out=$OUT)" \
  "$([[ $RC -ne 0 && "$OUT" == *scripts/hooks/tests/missed.test.sh* && "$OUT" != *test-ran.sh* && "$OUT" != *test-in-a-comment* ]] && echo 1 || echo 0)"
check "AC3 an oddly formatted SYNC_FILES entry is still checked (out=$OUT)" \
  "$([[ "$OUT" == *tests/tabbed.test.sh* ]] && echo 1 || echo 0)"

printf 'bash scripts/hooks/tests/missed.test.sh\nbash tests/tabbed.test.sh\n' >> "$fx/scripts/verify"
OUT="$(bash "$CHECK" "$fx" 2>&1)"; RC=$?
check "AC3 the check passes when verify runs every synced test (rc=$RC out=$OUT)" "$([[ $RC -eq 0 ]] && echo 1 || echo 0)"

printf 'FILES=(\n  scripts/test-ran.sh\n)\n' > "$fx/scripts/sync-workflow.sh"
OUT="$(bash "$CHECK" "$fx" 2>&1)"; RC=$?
check "AC3 the check fails when it can't find SYNC_FILES (rc=$RC)" "$([[ $RC -ne 0 ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
