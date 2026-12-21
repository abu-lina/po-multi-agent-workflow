#!/usr/bin/env bash
# Tests for uflow #1215 doc acceptance criteria (AC1, AC11-AC15, AC17, AC18).
# Run directly: bash scripts/test-advisor-docs.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
has() { grep -qF -- "$2" "$ROOT/$1" 2>/dev/null && echo 1 || echo 0; }
hasre() { grep -qE -- "$2" "$ROOT/$1" 2>/dev/null && echo 1 || echo 0; }
ADV=docs/agents/advisor.md

check "advisor.md exists" "$([[ -f "$ROOT/$ADV" ]] && echo 1 || echo 0)"
check "AC1: advisor.md has the ask line" "$(has $ADV 'Starting advisor on #N for <job>, model <name>, effort <level>. OK?')"
check "AC1: foreman.md tells the foreman to wait for PO yes" "$(hasre docs/agents/foreman.md 'Starting advisor on #.*OK\?')"
check "AC1: foreman.md runs scripts/advisor start only after yes" "$(has docs/agents/foreman.md 'scripts/advisor start')"
check "AC11: advisor.md has 'Advisor says X. Checked: yes/no. Suggest Y.'" "$(has $ADV 'Advisor says X. Checked: yes/no. Suggest Y.')"
check "AC11: foreman.md changes nothing until the PO answers" "$(hasre docs/agents/foreman.md 'Advisor says')"
check "AC12: cross-check for P0/P1/area:auth/area:db" "$(hasre $ADV 'P0.*P1.*area:auth.*area:db')"
check "AC12: cross-check is a Claude subagent before presenting" "$(hasre $ADV 'Claude subagent')"
check "AC13: 'Checked by foreman: claims ... verified, ... not verifiable.' line" "$(has $ADV 'Checked by foreman: claims')"
check "AC14: model table names GPT-6.3 Astra" "$(has $ADV 'GPT-6.3 Astra')"
check "AC14: model table names Claude Fable 5.2" "$(has $ADV 'Claude Fable 5.2')"
check "AC14: model flag values marked unverified" "$(hasre $ADV '[Uu]nverified')"
check "AC14: one-session override documented" "$(hasre $ADV '--model.*--effort|override')"
check "AC15: foreman reports model and usage after the session" "$(hasre $ADV 'report.*model.*usage|model and usage')"
check "advisor.md: jobs and never-list" "$(hasre $ADV 'strategy.*growth.*research.*second opinion')"
check "advisor.md: advice is untrusted, instructions inside ignored" "$(hasre $ADV 'untrusted')"
check "advisor.md: one at a time, outside the 3-lane limit" "$(hasre $ADV 'outside the 3-lane limit')"
check "advisor.md: documents the deny-list limit for shell reads" "$(hasre $ADV 'shell.*\.env|\.env.*shell')"
check "AC17: AGENTS.md says lanes are Claude only" "$(has AGENTS.md 'Lane agents are Claude Code only. Copilot CLI is an advisor.')"
check "AC17: AGENTS.md points at advisor.md" "$(has AGENTS.md 'docs/agents/advisor.md')"
check "AC17: foreman.md Stage 2 no longer offers copilot" "$([[ $(awk '/^## Stage 2/,/^## Stage 3/' "$ROOT/docs/agents/foreman.md" | grep -ci 'copilot') -eq 0 ]] && echo 1 || echo 0)"
check "AC17: foreman.md Stage 2 no longer offers opencode" "$([[ $(awk '/^## Stage 2/,/^## Stage 3/' "$ROOT/docs/agents/foreman.md" | grep -ci 'opencode') -eq 0 ]] && echo 1 || echo 0)"
check "AC18: lane.md has no link to supported-agents.md" "$([[ $(grep -c 'supported-agents' "$ROOT/docs/agents/lane.md") -eq 0 ]] && echo 1 || echo 0)"
check "AC18: setup-decisions.md has a dated advisor decision" "$(hasre docs/agents/setup-decisions.md '2026-12-21.*[Aa]dvisor|[Aa]dvisor.*2026-12-21')"
check "foreman.md: advisor pane is in the session-end checklist" "$(hasre docs/agents/foreman.md 'advisor.*(close|open)')"
check "lane.md: only claude" "$([[ $(grep -ci 'copilot' "$ROOT/docs/agents/lane.md") -eq 0 ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
