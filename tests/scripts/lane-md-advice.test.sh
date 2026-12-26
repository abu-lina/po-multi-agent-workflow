#!/usr/bin/env bash
# Tests for #136: lane.md busy-port advice and the scripts it names.
# Run directly: bash tests/scripts/lane-md-advice.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LANE="$ROOT/docs/agents/lane.md"
SYNC="$ROOT/scripts/sync-workflow.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

section4="$(sed -n '/^## 4\. Verify/,/^## 5\./p' "$LANE")"
para="$(printf '%s\n' "$section4" | grep 'E2E_REUSE_SERVER' )"

# AC1: the free-port instruction comes first; reuse is an exception, and the blocked rule stays.
free_pos="$(printf '%s' "$para" | grep -ob 'free port' | head -n 1 | cut -d: -f1)"
reuse_pos="$(printf '%s' "$para" | grep -ob 'E2E_REUSE_SERVER' | head -n 1 | cut -d: -f1)"
check "AC1 free port is named before E2E_REUSE_SERVER" \
  "$([[ -n "$free_pos" && -n "$reuse_pos" && "$free_pos" -lt "$reuse_pos" ]] && echo 1 || echo 0)"
check "AC1 reuse is not offered as an equal 'or' option" \
  "$(printf '%s' "$para" | grep -qE 'Either point|, or set `E2E_REUSE_SERVER' && echo 0 || echo 1)"
check "AC1 reuse is limited to projects whose Playwright config verifies the target" \
  "$(printf '%s' "$para" | grep -qi 'config verif' && echo 1 || echo 0)"
check "AC1 the 'blocked: dev port busy, server target not confirmed local' rule stays" \
  "$(grep -qF 'blocked: dev port busy, server target not confirmed local' "$LANE" && echo 1 || echo 0)"

# AC2: every scripts/ path lane.md names is synced, or described as project-specific.
array="$(sed -n '/^SYNC_FILES=(/,/^)/p' "$SYNC")"
bad=""
for p in $(grep -oE 'scripts/[A-Za-z0-9_.-]+(\.sh)?' "$LANE" | sort -u); do
  [[ "$p" == scripts/verify || "$p" == *- ]] && continue # per-project on purpose; "scripts/test-<name>.sh" is a placeholder
  printf '%s\n' "$array" | grep -qxF "  $p" || bad="$bad $p"
done
check "AC2 every scripts/ path in lane.md is synced (unsynced:${bad:- none})" "$([[ -z "$bad" ]] && echo 1 || echo 0)"
check "AC2 scripts/verify is described as project-specific" \
  "$(grep -qiE 'scripts/verify.*(per-project|project-specific)|(per-project|project-specific).*scripts/verify' "$LANE" && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
