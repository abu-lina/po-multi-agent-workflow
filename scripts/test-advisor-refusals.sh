#!/usr/bin/env bash
# Tests for uflow #1215 advisor refusals (AC1, AC2, AC10) and start rollback.
# Run directly: bash scripts/test-advisor-refusals.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

# AC1: without PO approval the script asks and starts nothing.
reset
out="$(adv start 42 strategy)"; rc=$?
check "AC1: no approval -> asks 'Starting advisor on #42 for strategy, model Claude Fable 5.2, effort max. OK?'" \
  "$(yes_if grep -qF 'Starting advisor on #42 for strategy, model Claude Fable 5.2, effort max. OK?' <<< "$out")"
check "AC1: no approval -> exit non-zero" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC1: no approval -> no pane opened" "$([[ $(splits) -eq 0 ]] && echo 1 || echo 0)"
check "AC1: no approval -> no state left behind" "$([[ -z "$(find "$ADVISOR_HOME" -name open 2>/dev/null)" ]] && echo 1 || echo 0)"
out="$(adv start 42 second-opinion)"
check "AC1: second opinion names GPT-6.3 Astra at max" \
  "$(yes_if grep -qF 'for second-opinion, model GPT-6.3 Astra, effort max. OK?' <<< "$out")"

# AC2: no issue number, or a bad one, is refused and no pane opens.
reset
for args in "start" "start strategy" "start abc strategy" "start 0 strategy" "start 42" "start 42 coding" "start 42 strategy --bogus"; do
  # shellcheck disable=SC2086
  out="$(adv $args --po-ok)"; rc=$?
  check "AC2: 'advisor $args' is refused" "$([[ $rc -ne 0 && -n "$out" ]] && echo 1 || echo 0)"
done
check "AC2: refusals open no pane" "$([[ $(splits) -eq 0 ]] && echo 1 || echo 0)"
out="$(adv start --po-ok)"
check "AC2: missing issue says so" "$(yes_if grep -qi 'issue number' <<< "$out")"

# AC10: a second advisor is refused while one is open.
reset
out="$(adv start 42 strategy --po-ok)"; rc=$?
check "AC10: first advisor starts" "$([[ $rc -eq 0 && $(splits) -eq 1 ]] && echo 1 || echo 0)"
out="$(adv start 43 research --po-ok)"; rc=$?
check "AC10: second advisor refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC10: refusal names the open advisor" "$(yes_if grep -q '#42' <<< "$out")"
check "AC10: no second pane" "$([[ $(splits) -eq 1 ]] && echo 1 || echo 0)"

# Rollback: a failed rex split leaves nothing resumable behind.
reset
MOCK_SPLIT_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "rollback: failed split exits non-zero" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
out="$(adv start 42 strategy --po-ok)"; rc=$?
check "rollback: a retry after a failed split works" "$([[ $rc -eq 0 ]] && echo 1 || echo 0)"

# Not inside a Rex terminal.
reset
out="$(env -u REX_SESSION -u REX_BLOCK PATH="$bin:$PATH" bash -c 'cd "$1" && bash "$2" start 42 strategy --po-ok' _ "$repo" "$ADVISOR" 2>&1)"; rc=$?
check "start outside Rex is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"

# Gate: an issue gh cannot read is refused before any pane opens.
reset
MOCK_GH_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "unreadable issue is refused, no pane" "$([[ $rc -ne 0 && $(splits) -eq 0 ]] && echo 1 || echo 0)"

finish
