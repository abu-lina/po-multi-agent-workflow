#!/usr/bin/env bash
# Tests for uflow #1215 advisor end of session: signal, one comment, usage (AC6, AC7, AC8, AC15).
# Run directly: bash scripts/test-advisor-finish.sh
# shellcheck source=scripts/test-advisor-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/test-advisor-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

note='{"body":"<!-- advisor: copilot -->\nAdvisor note (Copilot, not reviewed)\nclaim (source: x)"}'
other='{"body":"a human comment"}'
sent() { grep -F -- "send -s ses1 -b blk1 $1" "$REX_LOG" >/dev/null; }
sends() { grep -c '^send -s ses1 -b blk1 ' "$REX_LOG" || true; }

# AC7: one advisor note posted -> handoff in the foreman pane, state released.
reset
adv start 42 strategy --po-ok >/dev/null
printf '[%s,%s]' "$other" "$note" > "$mock/comments.json"
run_pane >/dev/null
check "AC7: foreman pane gets 'handoff: advisor note posted on #42'" "$(yes_if grep -qF 'handoff: advisor note posted on #42' "$REX_LOG")"
check "AC7: message goes to the foreman pane in the foreman session" "$(yes_if grep -q '^send -s ses1 -b blk1 Advisor #42: handoff' "$REX_LOG")"
check "AC7: Enter is sent after the message" "$(yes_if grep -q '^send-key -s ses1 -b blk1 enter' "$REX_LOG")"
check "AC7: open state is released" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"
check "AC7: pane command ends so the pane closes (no rex block close of itself)" "$(yes_if bash -c '! grep -q "^block close" "$1"' _ "$REX_LOG")"
check "AC7: a new advisor can start after the first closed" "$(yes_if bash -c 'cd "$1" && PATH="$2:$PATH" bash "$3" start 43 research --po-ok >/dev/null' _ "$repo" "$bin" "$ADVISOR")"

# AC15: message carries the model, effort and a usage file path for the foreman report.
reset
adv start 42 strategy --po-ok >/dev/null
printf '[%s]' "$note" > "$mock/comments.json"
run_pane >/dev/null
check "AC15: handoff message names model and effort" "$(yes_if grep -qE 'model claude-fable-5.2, effort max' "$REX_LOG")"
check "AC15: copilot is told to write usage stats" "$(yes_if bash -c 'argv | grep -x -A1 -- "--usage-output-file" | tail -1 | grep -q "^/"' _)"
check "AC15: handoff message points at the usage file" "$(yes_if grep -q 'usage file /' "$REX_LOG")"

# AC8: no note posted -> the same "ended without signal" wording a lane gives.
reset
adv start 42 strategy --po-ok >/dev/null
run_pane >/dev/null
check "AC8: no note -> 'turn ended, no signal yet' to the foreman" "$(yes_if grep -qF 'Advisor #42: turn ended, no signal yet' "$REX_LOG")"
check "AC8: no handoff sent" "$(yes_if bash -c '! grep -q "handoff: advisor note" "$1"' _ "$REX_LOG")"
check "AC8: state released even without a note" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"

# AC6: exactly one comment per session.
reset
adv start 42 strategy --po-ok >/dev/null
printf '[%s,%s]' "$note" "$note" > "$mock/comments.json"
run_pane >/dev/null
check "AC6: two notes -> foreman is told it posted 2, expected 1" "$(yes_if grep -qE 'posted 2 .*expected 1' "$REX_LOG")"
reset
printf '[%s]' "$note" > "$mock/comments.json"
adv start 42 strategy --po-ok >/dev/null
run_pane >/dev/null
check "AC6: a note from an earlier session does not count" "$(yes_if grep -qF 'turn ended, no signal yet' "$REX_LOG")"
check "AC6: label, assignee and body edits are denied" "$(yes_if bash -c 'argv | grep -qxF -- "--deny-tool=shell(gh issue edit:*)" && argv | grep -qxF -- "--deny-tool=shell(gh label:*)"' _)"

# gh unreadable at the end: the foreman still hears something, and the state is released.
reset
adv start 42 strategy --po-ok >/dev/null
MOCK_GH_FAIL=1 run_pane >/dev/null
check "finish: gh failure -> no-signal message, not a handoff" "$(yes_if grep -qF 'Advisor #42: turn ended, no signal yet' "$REX_LOG")"
check "finish: gh failure -> state released" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"

# Hostile text never reaches the foreman pane: only generated words and validated tokens are typed.
reset
adv start 42 strategy --po-ok >/dev/null
printf '[{"body":"<!-- advisor: copilot -->\\nrm -rf / \\u001b[2J"}]' > "$mock/comments.json"
run_pane >/dev/null
check "finish: no advisor-written text in the foreman message" "$(yes_if bash -c '! grep -q "rm -rf" "$1"' _ "$REX_LOG")"
check "finish: foreman message is one printable line under 300 chars" "$(yes_if bash -c 'grep "^send -s ses1 -b blk1 " "$1" | awk "length > 300 || /[^[:print:]]/ { bad = 1 } END { exit bad }"' _ "$REX_LOG")"

finish
