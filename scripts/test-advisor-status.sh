#!/usr/bin/env bash
# Tests for uflow #1215 advisor in lane status and foreman-handover (AC9).
# Run directly: bash scripts/test-advisor-status.sh
# shellcheck source=scripts/test-advisor-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/test-advisor-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

reset
out="$(inrepo bash "$SCRIPTS/lane" status)"
check "AC9: lane status shows no advisor when none is open" "$(yes_if bash -c '! grep -qi advisor <<< "$1"' _ "$out")"
out="$(inrepo bash "$SCRIPTS/foreman-handover" check)"; rc=$?
check "AC9: handover check does not mention an advisor when none is open" "$(yes_if bash -c '! grep -qi advisor <<< "$1"' _ "$out")"

adv start 42 strategy --po-ok >/dev/null
out="$(inrepo bash "$SCRIPTS/lane" status)"
check "AC9: lane status lists the open advisor" "$(yes_if grep -qE 'advisor.*#42|#42.*advisor' <<< "$out")"
check "AC9: lane status shows the job" "$(yes_if grep -q 'strategy' <<< "$out")"
out="$(inrepo bash "$SCRIPTS/foreman-handover" check)"; rc=$?
check "AC9: handover check is blocked" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC9: handover check says 'Session end blocked' and names the advisor" "$(yes_if bash -c 'grep -q "Session end blocked" <<< "$1" && grep -q "advisor #42" <<< "$1"' _ "$out")"
out="$(inrepo bash "$SCRIPTS/foreman-handover" run)"; rc=$?
check "AC9: handover run refuses while an advisor is open" "$([[ $rc -ne 0 ]] && grep -q 'advisor #42' <<< "$out" && echo 1 || echo 0)"

# A pane that vanished without finishing still blocks, with the way out named.
out="$(MOCK_PANE_GONE=1 adv list)"
check "AC9: list flags a vanished pane and names 'advisor clear'" "$(yes_if grep -q 'advisor clear 42' <<< "$out")"
adv clear 42 >/dev/null
check "AC9: advisor clear releases the state" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"
out="$(inrepo bash "$SCRIPTS/foreman-handover" check)"
check "AC9: once closed, handover check is no longer blocked by it" "$(yes_if bash -c '! grep -q "advisor #42" <<< "$1"' _ "$out")"

finish
