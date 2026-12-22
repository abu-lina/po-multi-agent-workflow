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
# #1222 AC8: where the token lives, its permissions, web_fetch for all URLs and what it exposes, set up once.
check "AC8: advisor.md says the token lives in the login keychain only, with the item name" "$(adv_md | grep -qi 'login keychain' && adv_md | grep -q 'po-advisor-copilot' && adv_md | grep -qi 'no token file' && echo 1 || echo 0)"
check "AC8: advisor.md gives the permissions 700 and 600 and says the PAT has only Copilot Requests" "$(adv_md | grep -q '700' && adv_md | grep -q '600' && adv_md | grep -q 'Copilot Requests' && echo 1 || echo 0)"
check "AC8: advisor.md says web_fetch allows all URLs by PO decision and names exfiltration" "$(adv_md | grep -qi 'all URLs' && adv_md | grep -qi 'PO decision' && adv_md | grep -qi 'exfiltrat' && echo 1 || echo 0)"
check "AC8: advisor.md says the token is set up once with scripts/advisor token, and covers expiry and renewal" "$(adv_md | grep -qi 'once' && adv_md | grep -q 'scripts/advisor token' && adv_md | grep -qi 'expir' && adv_md | grep -qi 'renew' && echo 1 || echo 0)"
check "advisor.md says the advisor runs under the company GHE tenant" "$(adv_md | grep -q 'mercedes-benz.ghe.com' && echo 1 || echo 0)"
check "advisor.md no longer describes a pane, copilot login or a persistent Copilot home" "$([[ -s "$ROOT/docs/agents/advisor.md" ]] && ! adv_md | grep -qiE 'advisor pane|login every run|Copilot asks before it fetches|scripts/advisor login' && echo 1 || echo 0)"
# Real sessions (2026-12-22, CLI 1.0.106): each proof is recorded as tested or untested.
for t in 'copilot login not saved' 'env token works' 'resume keeps context' 'unlisted tool denied' 'web_fetch headless'; do
  check "advisor.md records the real-session result for: $t" "$(adv_md | grep -iE "^- \*\*(Tested|Untested) 2026-12-22\*\* .*$t" | grep -q '1.0.106' && echo 1 || echo 0)"
done
check "foreman.md: the foreman relays PO questions with scripts/advisor ask, then finish" "$(fm | grep -q 'scripts/advisor ask' && fm | grep -q 'scripts/advisor finish' && fm | grep -q 'scripts/advisor token' && echo 1 || echo 0)"
check "S1: advisor.md lists the deny hosts under both schemes, ADVISOR_DENY_HOSTS, best-effort, and a filtering proxy" "$(adv_md | grep -q 'ADVISOR_DENY_HOSTS' && adv_md | grep -qi 'best.effort' && adv_md | grep -qi 'filtering proxy' && adv_md | grep -q '169.254.169.254' && echo 1 || echo 0)"
check "S1: advisor.md records the real web_fetch loopback test" "$(adv_md | grep -iE "^- \*\*Tested 2026-12-22\*\*.*web_fetch against local servers" | grep -q '1.0.106' && echo 1 || echo 0)"
check "S2: advisor.md and foreman.md describe the presented hash gate" "$(adv_md | grep -q 'sha256' && adv_md | grep -q 'note <N> --presented' && fm | grep -q 'post it' && echo 1 || echo 0)"
check "S3: advisor.md says the host fails closed and what the keychain protects" "$(adv_md | grep -qi 'fails closed' && adv_md | grep -qi 'disk theft' && adv_md | grep -qi 'default effort is max' && echo 1 || echo 0)"
check "R1: advisor.md names HOST_RE as the extension point and says it is not read from env or keychain" "$(adv_md | grep -q 'HOST_RE' && adv_md | grep -qi 'extension point' && adv_md | grep -qi 'not read from the environment or the keychain' && echo 1 || echo 0)"
check "round3: advisor.md says an older session has no stored DENY_HOSTS (clear then start) and records the keychain dialog as not confirmed" "$(adv_md | grep -qi 'before this change' && adv_md | grep -q 'DENY_HOSTS' && adv_md | grep -qi 'not confirmed' && adv_md | grep -q 'Always Allow' && adv_md | grep -q 'returned immediately' && echo 1 || echo 0)"
check "foreman.md: no pane wait for an advisor" "$(! fm | grep -qE 'advisor.*pane|signal in this pane' && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
