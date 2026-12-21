#!/usr/bin/env bash
# Tests for uflow #1215 AC16: lanes are Claude-only.
# Run directly: bash scripts/test-lane-claude-only.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"

for agent in copilot opencode; do
  reset
  out="$(inrepo bash "$SCRIPTS/lane" start 42 some-slug "$agent")"; rc=$?
  check "AC16: lane start ... $agent is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
  check "AC16: $agent message says 'Lanes are Claude-only; use scripts/advisor for Copilot'" \
    "$(yes_if grep -qF 'Lanes are Claude-only; use scripts/advisor for Copilot' <<< "$out")"
  check "AC16: $agent starts no pane and no worktree" "$([[ $(splits) -eq 0 && ! -d "$repo/.worktrees" ]] && echo 1 || echo 0)"
  check "AC16: $agent makes no gh call" "$([[ ! -s "$GH_LOG" ]] && echo 1 || echo 0)"
done

reset
out="$(inrepo bash -c 'source "$1"; lane 42 slug copilot' _ "$SCRIPTS/lane.sh")"; rc=$?
check "AC16: the sourced lane function refuses copilot too" "$([[ $rc -ne 0 ]] && grep -qF 'Lanes are Claude-only' <<< "$out" && echo 1 || echo 0)"

reset
out="$(inrepo bash "$SCRIPTS/lane" start 42 some-slug claude)"
check "AC16: claude is not refused for being claude" "$(yes_if bash -c '! grep -qF "Claude-only" <<< "$1"' _ "$out")"
out="$(inrepo bash "$SCRIPTS/lane" start 42 some-slug gpt)"; rc=$?
check "AC16: other agent names are still rejected" "$([[ $rc -ne 0 ]] && grep -qi 'agent' <<< "$out" && echo 1 || echo 0)"
check "AC16: usage line no longer offers copilot or opencode" "$(yes_if bash -c '! grep -E "^\s*printf .usage: scripts/lane" "$1/lane" | grep -qE "copilot|opencode"' _ "$SCRIPTS")"
check "AC16: lane.sh has no copilot or opencode command builder" "$(yes_if bash -c '! grep -qE -e "--allow-tool|&& (copilot|opencode)" "$1/lane.sh"' _ "$SCRIPTS")"

finish
