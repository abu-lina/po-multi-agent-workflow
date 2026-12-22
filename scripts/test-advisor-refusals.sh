#!/usr/bin/env bash
# Tests for uflow #1215/#1222 advisor refusals (AC1, AC2, AC10), start rollback and the lock trap.
# Run directly: bash scripts/test-advisor-refusals.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

# AC1: without PO approval the script asks and starts nothing.
reset
out="$(adv start 42 strategy)"; rc=$?
check "AC1: no approval -> asks 'Starting advisor on #42 for strategy, model claude-fable-5.2, effort max. OK?'" \
  "$(yes_if grep -qF 'Starting advisor on #42 for strategy, model claude-fable-5.2, effort max. OK?' <<< "$out")"
check "AC1: no approval -> non-zero, copilot never ran, no pane" "$([[ $rc -ne 0 && $(calls) -eq 0 && $(splits) -eq 0 ]] && echo 1 || echo 0)"
check "AC1: the ask says --po-ok only after an explicit yes" "$(yes_if grep -q 'explicit yes' <<< "$out")"
out="$(adv start 42 second-opinion)"
check "AC1: second opinion runs gpt-6.3-astra at max" "$(yes_if grep -qF 'for second-opinion, model gpt-6.3-astra, effort max. OK?' <<< "$out")"

# AC2: no issue number, or a bad one, is refused and no pane opens.
reset
for args in "start" "start strategy" "start abc strategy" "start 0 strategy" "start 42" "start 42 coding" "start 42 strategy --bogus" \
  "start 42 strategy --model x;rm --effort max" "start 42 strategy --effort turbo"; do
  # shellcheck disable=SC2086
  out="$(adv $args --po-ok)"; rc=$?
  check "AC2: 'advisor $args' is refused" "$([[ $rc -ne 0 && -n "$out" ]] && echo 1 || echo 0)"
done
check "AC2: refusals run no copilot" "$([[ $(calls) -eq 0 ]] && echo 1 || echo 0)"
out="$(adv start --po-ok)"
check "AC2: missing issue says so" "$(yes_if grep -qi 'issue number' <<< "$out")"

# AC10: a second advisor is refused while one is open.
reset
adv start 42 strategy --po-ok >/dev/null; rc=$?
check "AC10: first advisor starts" "$([[ $rc -eq 0 && $(calls) -eq 1 ]] && echo 1 || echo 0)"
out="$(adv start 43 research --po-ok)"; rc=$?
check "AC10: second advisor refused, names #42, no second copilot run" "$([[ $rc -ne 0 && $(calls) -eq 1 ]] && grep -q '#42' <<< "$out" && echo 1 || echo 0)"

# Rollback: an unreadable issue leaves nothing behind and copilot never runs.
reset
MOCK_GH_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "rollback: unreadable issue is refused, copilot never ran, no lock" "$([[ $rc -ne 0 && $(calls) -eq 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"
(cd "$repo" && env -u REX_SESSION -u REX_BLOCK PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1); rc=$?
check "headless: start needs no Rex session" "$([[ $rc -eq 0 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null

# Item 7: a kill during start (slow gh) releases the lock, so the session end is not blocked.
reset
(cd "$repo" && MOCK_GH_SLOW=2 PATH="$bin:$PATH" exec bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1) &
pid=$!
for _ in $(seq 1 100); do [[ -n "$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-*' 2>/dev/null | head -1)" ]] && break; sleep 0.1; done
kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
check "trap: TERM during start leaves no lock" "$([[ -z "$(adv list)" && ! -d "$(find "$ADVISOR_HOME" -name open -type d 2>/dev/null | head -1)" ]] && echo 1 || echo 0)"
mkdir -p "$ADVISOR_HOME"/x; st="$(dirname "$(find "$ADVISOR_HOME" -type d -name scratch | head -1)")"
mkdir -p "$st/open"
check "clear: a lock with no env is listed as clearable" "$(yes_if grep -q 'clear' <<< "$(adv list)")"
adv clear 42 >/dev/null
check "clear: removes a lock with no env" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"

finish
