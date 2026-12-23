#!/usr/bin/env bash
# Tests for #93 acceptance criteria: one sync rule, the foreman rebases idle lanes.
# Run directly: bash scripts/test-sync-rule-docs.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { "$@" >/dev/null 2>&1 && echo 1 || echo 0; }
f() { cat "$ROOT/$1" 2>/dev/null; }
stage6() { awk '/^## Stage 6/,/^## Stage 7/' "$ROOT/docs/agents/foreman.md"; }
# Every line in AGENTS.md and docs/agents/ that mentions rebase, minus records of decisions already superseded.
hits() { grep -rniE 'rebas' "$ROOT/AGENTS.md" "$ROOT/docs/agents/" | grep -viE 'superseded|Merge method'; }

# AC1
check "AC1: AGENTS.md allows only the foreman to rebase and push with --force-with-lease" "$(yes_if grep -qE 'Only the foreman may rebase.*--force-with-lease' "$ROOT/AGENTS.md")"
check "AC1: AGENTS.md still bans plain --force and pushing main" "$(f AGENTS.md | grep -qE 'never `--force`' && echo 1 || echo 0)"
check "AC1: AGENTS.md keeps 'The owner merges, one PR at a time'" "$(yes_if grep -qF 'The owner merges, one PR at a time' "$ROOT/AGENTS.md")"
# AC2
check "AC2: Stage 6 says rebase only idle lanes" "$(stage6 | grep -qiE 'idle' && stage6 | grep -qiE 'handoff, checkpoint or blocked' && echo 1 || echo 0)"
check "AC2: Stage 6 has the abort-and-brief conflict flow" "$(stage6 | grep -qF 'git rebase --abort' && stage6 | grep -qiE 'brief' && echo 1 || echo 0)"
check "AC2: Stage 6 has the re-verify rule" "$(stage6 | grep -qiE 'clean rebase reruns nothing' && stage6 | grep -qiE 're-verif' && echo 1 || echo 0)"
check "AC2: no auto-merge or first-green-merges-first in foreman.md" "$(! f docs/agents/foreman.md | grep -qiE 'auto-merge|first-green' && echo 1 || echo 0)"
# AC3
check "AC3: pr-loop.md states the same rule" "$(f docs/agents/pr-loop.md | grep -qiE 'only the foreman rebases' && echo 1 || echo 0)"
check "AC3: lane.md states the same rule" "$(f docs/agents/lane.md | grep -qiE 'only when the foreman asks' && echo 1 || echo 0)"
check "AC3: no update-branch left in pr-loop.md or lane.md" "$(! grep -qF 'update-branch' "$ROOT/docs/agents/pr-loop.md" "$ROOT/docs/agents/lane.md" && echo 1 || echo 0)"
# AC4: every rebase hit carries the same rule (foreman-only, or lane only when asked, or conflict flow commands)
bad="$(hits | grep -viE 'foreman|only when|--abort|origin/main|force-with-lease|re-verif|conflict' || true)"
check "AC4: every rebase hit states the rule (bad: ${bad:-none})" "$([[ -z "$bad" ]] && echo 1 || echo 0)"
check "AC4: no hit says lanes never rebase or never rebase unless the owner asks" "$(! hits | grep -qiE 'lanes never rebase|never rebase|unless asked' && echo 1 || echo 0)"
# AC5
check "AC5: foreman.md lane limit is 5, no 3-lane limit anywhere in docs/agents" "$(f docs/agents/foreman.md | grep -qE 'Maximum 5 active lanes' && ! grep -rqE '3-lane|Maximum 3' "$ROOT/docs/agents/" && echo 1 || echo 0)"
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
