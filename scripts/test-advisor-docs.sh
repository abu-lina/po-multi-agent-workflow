#!/usr/bin/env bash
# Tests for uflow #1215 doc acceptance criteria AC17 and AC18, plus the advisor doc existing.
# Run directly: bash scripts/test-advisor-docs.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
has() { grep -qF -- "$2" "$ROOT/$1" 2>/dev/null && echo 1 || echo 0; }
stage2() { awk '/^## Stage 2/,/^## Stage 3/' "$ROOT/docs/agents/foreman.md"; }

check "advisor.md exists and has the ask line" "$(has docs/agents/advisor.md 'Starting advisor on #N for <job>, model <name>, effort <level>. OK?')"
check "AC17: AGENTS.md says lanes are Claude only" "$(has AGENTS.md 'Lane agents are Claude Code only. Copilot CLI is an advisor.')"
check "AC17: foreman.md Stage 2 is non-empty and offers no copilot or opencode" "$([[ -n "$(stage2)" ]] && ! stage2 | grep -qiE 'copilot|opencode' && echo 1 || echo 0)"
check "AC18: lane.md has no supported-agents link" "$([[ -s "$ROOT/docs/agents/lane.md" ]] && ! grep -q 'supported-agents' "$ROOT/docs/agents/lane.md" && echo 1 || echo 0)"
check "AC18: setup-decisions.md has a dated advisor decision" "$(grep -qE '2026-12-21.*[Aa]dvisor' "$ROOT/docs/agents/setup-decisions.md" 2>/dev/null && echo 1 || echo 0)"
check "decisions 16 and 17 are kept, marked superseded" "$([[ $(grep -c 'Superseded 2026-12-21' "$ROOT/docs/agents/setup-decisions.md") -eq 2 ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
