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
# #139 replaced "The owner merges" with the foreman merging after the owner's checkpoint approval.
check "AC1: AGENTS.md keeps one merge at a time (foreman merges after the owner's checkpoint approval, #139)" \
  "$(yes_if grep -qF "foreman merges after the owner's checkpoint approval, one PR at a time" "$ROOT/AGENTS.md")"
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
rule_violations() { grep -viE 'foreman|only when|--abort|force-with-lease|re-verif|conflict' || true; }
bad="$(hits | rule_violations)"
check "AC4: every rebase hit states the rule (bad: ${bad:-none})" "$([[ -z "$bad" ]] && echo 1 || echo 0)"
check "AC4: no hit says lanes never rebase or never rebase unless the owner asks" "$(! hits | grep -qiE 'lanes never rebase|never rebase|unless asked' && echo 1 || echo 0)"
# AC13: a line that gives lanes free rein must trip the AC4 check
check "AC13: 'lanes may rebase freely onto origin/main' is flagged by the AC4 check" "$([[ -n "$(echo 'Lanes may rebase freely onto origin/main.' | rule_violations)" ]] && echo 1 || echo 0)"
# AC5
check "AC5: foreman.md lane limit is 5, no 3-lane limit anywhere in docs/agents" "$(f docs/agents/foreman.md | grep -qE 'Maximum 5 active lanes' && ! grep -rqE '3-lane|Maximum 3' "$ROOT/docs/agents/" && echo 1 || echo 0)"
# AC9
rule() { grep -E "^$1\\. " "$ROOT/AGENTS.md"; }
check "AC9: AGENTS.md rule 1 names the foreman's idle-lane rebase as the exception" "$(rule 1 | grep -qiE 'except.*foreman.*idle' && echo 1 || echo 0)"
check "AC9: AGENTS.md rule 5 has no owner-asks trigger for a rebase" "$(! rule 5 | grep -qiE 'owner asks' && rule 5 | grep -qiE 'only the foreman' && echo 1 || echo 0)"
check "AC9: no rebase hit in docs/agents names the owner as a trigger" "$(! hits | grep -iE 'owner (asks|says|tells)' | grep -qv '^$' && echo 1 || echo 0)"
# AC10
check "AC10: Stage 6 checks clean git status, fresh .lane-signal and rebase in progress" "$(stage6 | grep -qF 'git status' && stage6 | grep -qF '.lane-signal' && stage6 | grep -qiE 'rebase in progress' && echo 1 || echo 0)"
check "AC10: Stage 6 skips and briefs the lane when a check fails" "$(stage6 | grep -qiE 'skip' && echo 1 || echo 0)"
check "AC10: Stage 6 push line is 'git push --force-with-lease origin <branch>'" "$(stage6 | grep -qF 'push --force-with-lease origin <' && echo 1 || echo 0)"
check "AC10: foreman.md line 13 and the Stage 6 after-merge step both say idle lanes" "$(f docs/agents/foreman.md | grep -E '^- Open PRs as drafts|^3\. \*\*After each merge' | grep -ciE 'idle' | grep -qx 2 && echo 1 || echo 0)"
# AC11
check "AC11: lane limit is 5 with the LANE_MAX override, no 'arrives in #89' wording" "$(f docs/agents/foreman.md | grep -qE 'Maximum 5 active lanes.*LANE_MAX' && ! grep -q 'arrives in #89' docs/agents/foreman.md && echo 1 || echo 0)"
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
