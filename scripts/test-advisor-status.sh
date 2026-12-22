#!/usr/bin/env bash
# Tests for uflow #1215/#1222 advisor in lane status and foreman-handover (AC9), clear, and the note gate (AC12).
# Run directly: bash scripts/test-advisor-status.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

reset
check "AC9: lane status shows nothing about advisors when none is open" "$(yes_if absent_in advisor <(inrepo bash "$SCRIPTS/lane" status; echo x))"
out="$(inrepo bash "$SCRIPTS/foreman-handover" check 2>&1)"
check "AC9: handover check does not mention an advisor when none is open" "$(yes_if bash -c '! grep -qi advisor <<< "$1"' _ "$out")"

adv start 42 strategy --po-ok >/dev/null
out="$(inrepo bash "$SCRIPTS/lane" status)"
check "AC9: lane status lists the open advisor and its job" "$(yes_if grep -q 'advisor #42 (strategy) is still open' <<< "$out")"
if command -v zsh >/dev/null; then
  out="$(cd "$repo" && PATH="$bin:$PATH" zsh -c 'source "$1"; lane_status' _ "$SCRIPTS/lane.sh" 2>&1)"
  check "AC9: lane_status sourced from zsh lists the advisor too" "$(yes_if grep -q 'advisor #42' <<< "$out")"
fi
out="$(inrepo bash "$SCRIPTS/foreman-handover" check)"; rc=$?
check "AC9: handover check is blocked and names the advisor" "$([[ $rc -ne 0 ]] && grep -q 'Session end blocked' <<< "$out" && grep -q 'advisor #42' <<< "$out" && echo 1 || echo 0)"
out="$(inrepo bash "$SCRIPTS/foreman-handover" run)"; rc=$?
check "AC9: handover run refuses while an advisor is open" "$([[ $rc -ne 0 ]] && grep -q 'advisor #42' <<< "$out" && echo 1 || echo 0)"

sc4="$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-strategy-*' | head -1)"
out="$(adv clear 42)"; rc=$?
check "clear: cancels an open advisor (no pane to check), posts nothing, says so" "$([[ $rc -eq 0 && $(comments) -eq 0 ]] && grep -q 'nothing posted' <<< "$out" && echo 1 || echo 0)"
check "clear: the advisor's scratch folder is deleted" "$([[ -n "$sc4" && ! -e "$sc4" ]] && echo 1 || echo 0)"
check "AC9: advisor clear releases the slot" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"
out="$(inrepo bash "$SCRIPTS/foreman-handover" check 2>&1)"
check "AC9: once closed, handover check is not blocked by it" "$(yes_if bash -c '! grep -q "advisor #42" <<< "$1"' _ "$out")"
out="$(adv clear 42)"; rc=$?
check "clear: with nothing open it says so and fails" "$([[ $rc -ne 0 ]] && grep -q 'no open advisor' <<< "$out" && echo 1 || echo 0)"

# list refuses to print a forged job (terminal escapes) from the state file.
adv start 42 strategy --po-ok >/dev/null
adv start 42 strategy --po-ok >/dev/null
envf="$(find "$ADVISOR_HOME" -path '*/open/env')"
sed -i '' $'s/^JOB=.*/JOB=\e[2Jevil/' "$envf"
out="$(adv list)"
check "list: a forged JOB is not printed" "$([[ "$out" != *evil* && "$out" == *unreadable* ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null

# AC12: P0/P1/area:auth/area:db need a cross-check marker (keyed to the session) before the note may be presented.
sess() { write_note; adv start 42 strategy --po-ok >/dev/null; }   # left open: the gate runs before finish
reset; sess
out="$(adv note 42)"
check "AC12: plain issue -> 'cross-check required: no', --presented works" "$(grep -q 'cross-check required: no' <<< "$out" && grep -q 'may be presented' <<< "$(adv note 42 --presented)" && echo 1 || echo 0)"
for lbl in P0 P1 area:auth area:db; do
  reset; printf '{"labels":[{"name":"%s"},{"name":"type:feature"}]}' "$lbl" > "$mock/issue.json"; sess
  out="$(adv note 42)"
  check "AC12: $lbl -> cross-check required: yes" "$(yes_if grep -q 'cross-check required: yes' <<< "$out")"
  out="$(adv note 42 --presented)"; rc=$?
  check "AC12: $lbl -> --presented refused before a cross-check" "$([[ $rc -ne 0 ]] && grep -q 'cross-check' <<< "$out" && echo 1 || echo 0)"
  adv note 42 --cross-checked >/dev/null
  check "AC12: $lbl -> --presented allowed after --cross-checked" "$(yes_if grep -q 'may be presented' <<< "$(adv note 42 --presented)")"
done
reset; printf '{"labels":[{"name":"P2"},{"name":"area:ui"}]}' > "$mock/issue.json"; sess
check "AC12: P2 / area:ui -> no cross-check needed" "$(yes_if grep -q 'cross-check required: no' <<< "$(adv note 42)")"
reset; out="$(adv note 42 --cross-checked)"; rc=$?
check "AC12: a cross-check with no advisor session on record is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"

finish
