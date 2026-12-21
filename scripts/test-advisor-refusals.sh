#!/usr/bin/env bash
# Tests for uflow #1215 advisor refusals (AC1, AC2, AC10), start rollback and the lock trap.
# Run directly: bash scripts/test-advisor-refusals.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

# AC1: without PO approval the script asks and starts nothing.
reset
out="$(adv start 42 strategy)"; rc=$?
check "AC1: no approval -> asks 'Starting advisor on #42 for strategy, model claude-fable-5.1, effort max. OK?'" \
  "$(yes_if grep -qF 'Starting advisor on #42 for strategy, model claude-fable-5.1, effort max. OK?' <<< "$out")"
check "AC1: no approval -> non-zero, no pane, no state" "$([[ $rc -ne 0 && $(splits) -eq 0 && ! -e "$ADVISOR_HOME" ]] && echo 1 || echo 0)"
check "AC1: the ask says --po-ok only after an explicit yes" "$(yes_if grep -q 'explicit yes' <<< "$out")"
out="$(adv start 42 second-opinion)"
check "AC1: second opinion runs gpt-6-astra at max" "$(yes_if grep -qF 'for second-opinion, model gpt-6-astra, effort max. OK?' <<< "$out")"

# AC2: no issue number, or a bad one, is refused and no pane opens.
reset
for args in "start" "start strategy" "start abc strategy" "start 0 strategy" "start 42" "start 42 coding" "start 42 strategy --bogus" \
  "start 42 strategy --model nope-9" "start 42 strategy --model x;rm --effort max" "start 42 strategy --effort turbo"; do
  # shellcheck disable=SC2086
  out="$(adv $args --po-ok)"; rc=$?
  check "AC2: 'advisor $args' is refused" "$([[ $rc -ne 0 && -n "$out" ]] && echo 1 || echo 0)"
done
check "AC2: refusals open no pane" "$([[ $(splits) -eq 0 ]] && echo 1 || echo 0)"
check "AC2: a model the CLI doesn't list is refused by name" "$(yes_if grep -q "not in this Copilot CLI's model list" <<< "$(adv start 42 strategy --model nope-9 --po-ok)")"
out="$(adv start --po-ok)"
check "AC2: missing issue says so" "$(yes_if grep -qi 'issue number' <<< "$out")"

# AC10: a second advisor is refused while one is open.
reset
adv start 42 strategy --po-ok >/dev/null; rc=$?
check "AC10: first advisor starts" "$([[ $rc -eq 0 && $(splits) -eq 1 ]] && echo 1 || echo 0)"
out="$(adv start 43 research --po-ok)"; rc=$?
check "AC10: second advisor refused, names #42, no second pane" "$([[ $rc -ne 0 && $(splits) -eq 1 ]] && grep -q '#42' <<< "$out" && echo 1 || echo 0)"

# Rollback: a failed rex split leaves nothing behind; a retry works.
reset
MOCK_SPLIT_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "rollback: failed split exits non-zero, no lock left" "$([[ $rc -ne 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"
adv start 42 strategy --po-ok >/dev/null
check "rollback: a retry after a failed split works" "$([[ $(splits) -eq 2 ]] && echo 1 || echo 0)"
reset
MOCK_GH_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "rollback: unreadable issue is refused, no pane, no lock" "$([[ $rc -ne 0 && $(splits) -eq 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"
out="$(env -u REX_SESSION -u REX_BLOCK PATH="$bin:$PATH" bash -c 'cd "$1" && bash "$2" start 42 strategy --po-ok' _ "$repo" "$ADVISOR" 2>&1)"; rc=$?
check "start outside Rex is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"

# Item 7: a kill during start (slow gh) releases the lock, so the session end is not blocked.
reset
(cd "$repo" && MOCK_GH_SLOW=2 PATH="$bin:$PATH" exec bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1) &
pid=$!
sleep 1
kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
check "trap: TERM during start leaves no lock" "$([[ -z "$(adv list)" && ! -d "$(find "$ADVISOR_HOME" -name open -type d 2>/dev/null | head -1)" ]] && echo 1 || echo 0)"
mkdir -p "$ADVISOR_HOME"/x; st="$(dirname "$(find "$ADVISOR_HOME" -type d -name scratch | head -1)")"
mkdir -p "$st/open"
check "clear: a lock with no env is listed as clearable" "$(yes_if grep -q 'clear' <<< "$(adv list)")"
adv clear 42 >/dev/null
check "clear: removes a lock with no env" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"

finish
