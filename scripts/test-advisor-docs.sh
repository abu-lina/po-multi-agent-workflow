#!/usr/bin/env bash
# Tests for uflow #1215 doc acceptance criteria AC17 and AC18, plus uflow #1222 AC8 (advisor.md facts) and the foreman steps.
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

adv_md() { cat "$ROOT/docs/agents/advisor.md" 2>/dev/null; }
fm() { cat "$ROOT/docs/agents/foreman.md" 2>/dev/null; }
# #1222 AC8: where the token lives, its permissions, web_fetch for all URLs and what it exposes, login once.
check "AC8: advisor.md says where the Copilot home (and token) lives" "$(adv_md | grep -q '~/.po-advisor/copilot-home' && adv_md | grep -qiE 'token (is|lives|sits|was)' && echo 1 || echo 0)"
check "AC8: advisor.md gives the permissions 700 and 600" "$(adv_md | grep -q '700' && adv_md | grep -q '600' && echo 1 || echo 0)"
check "AC8: advisor.md says web_fetch allows all URLs by PO decision and names exfiltration" "$(adv_md | grep -qi 'all URLs' && adv_md | grep -qi 'PO decision' && adv_md | grep -qi 'exfiltrat' && echo 1 || echo 0)"
check "AC8: advisor.md says a login is needed only once" "$(adv_md | grep -qi 'login .*once\|once.*login' && adv_md | grep -q 'scripts/advisor login' && echo 1 || echo 0)"
check "advisor.md no longer describes a pane or 'login every run'" "$([[ -s "$ROOT/docs/agents/advisor.md" ]] && ! adv_md | grep -qiE 'advisor pane|fresh .COPILOT_HOME. is fresh|login every run|Copilot asks before it fetches' && echo 1 || echo 0)"
# Real sessions (2026-12-22, CLI 1.0.106): each of the four proofs is recorded as tested or untested.
for t in 'token location' 'resume keeps context' 'unlisted tool denied' 'web_fetch headless'; do
  check "advisor.md records the real-session result for: $t" "$(adv_md | grep -iE "^- \*\*(Tested|Untested) 2026-12-22\*\* .*$t" | grep -q '1.0.106' && echo 1 || echo 0)"
done
check "foreman.md: the foreman relays PO questions with scripts/advisor ask, then finish" "$(fm | grep -q 'scripts/advisor ask' && fm | grep -q 'scripts/advisor finish' && fm | grep -q 'scripts/advisor login' && echo 1 || echo 0)"
check "foreman.md: no pane wait for an advisor" "$(! fm | grep -qE 'advisor.*pane|signal in this pane' && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
