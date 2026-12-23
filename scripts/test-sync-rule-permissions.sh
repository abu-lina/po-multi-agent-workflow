#!/usr/bin/env bash
# Tests for #93 AC8: .claude/settings.json lets the foreman rebase and --force-with-lease push a
# lane branch, and still denies --force, -f and any push to main.
# Run directly: bash scripts/test-sync-rule-permissions.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/.claude/settings.json"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
command -v jq >/dev/null || { echo "FAIL: jq missing"; exit 1; }

# shortcut: Bash(...) entries are matched as shell globs where * is any text. Claude Code's matcher
# may differ on edge cases; upgrade if a rule needs more than prefix and * wildcards.
matches() { # $1 = permission list (allow|deny), $2 = command
  local p
  while IFS= read -r p; do
    p="${p#Bash(}"; p="${p%)}"
    # shellcheck disable=SC2053 # the pattern is the point
    [[ "$2" == $p ]] && return 0
  done < <(jq -r ".permissions.$1[] | select(startswith(\"Bash(\"))" "$S")
  return 1
}
allowed() { matches allow "$1" && ! matches deny "$1"; }

for c in \
  "git push --force-with-lease origin chore/93-sync-rule" \
  "git -C .worktrees/93-sync-rule push --force-with-lease origin chore/93-sync-rule" \
  "git rebase origin/main" \
  "git -C .worktrees/93-sync-rule rebase origin/main"; do
  if allowed "$c"; then pass "AC8: allowed: $c"; else fail "AC8: allowed: $c"; fi
done
for c in \
  "git push --force origin chore/93-sync-rule" \
  "git push -f origin chore/93-sync-rule" \
  "git push origin chore/93-sync-rule --force" \
  "git push origin chore/93-sync-rule -f" \
  "git push origin main" \
  "git push --force-with-lease origin main" \
  "git push origin HEAD:main" \
  "git -C .worktrees/93-sync-rule push --force origin chore/93-sync-rule" \
  "git -C .worktrees/93-sync-rule push origin main"; do
  if allowed "$c"; then fail "AC8: denied: $c"; else pass "AC8: denied: $c"; fi
done
for c in \
  "git push origin +chore/93-sync-rule" \
  "git push origin +HEAD:chore/93-sync-rule" \
  "git push --mirror origin" \
  "git push origin --delete chore/93-sync-rule" \
  "git push origin -d chore/93-sync-rule" \
  "git push origin HEAD:refs/heads/main" \
  "git -C .worktrees/93-sync-rule push origin +chore/93-sync-rule" \
  "git -C .worktrees/93-sync-rule push --mirror origin" \
  "git -C .worktrees/93-sync-rule push origin --delete chore/93-sync-rule" \
  "git -C .worktrees/93-sync-rule push origin HEAD:refs/heads/main"; do
  if allowed "$c"; then fail "AC12: denied: $c"; else pass "AC12: denied: $c"; fi
done
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
