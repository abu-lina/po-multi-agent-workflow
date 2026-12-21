#!/usr/bin/env bash
# Tests for uflow #1215 advisor pane, permission flags and models (AC3, AC4, AC14, AC19).
# Run directly: bash scripts/test-advisor-permissions.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

reset
adv start 42 strategy --po-ok >/dev/null
run_pane >/dev/null

# AC3: pane label, scratch folder outside the repo, no worktree.
check "AC3: rex split labels the pane advisor-42-strategy" "$(yes_if grep -q '^split .*--label advisor-42-strategy' "$REX_LOG")"
check "AC3: pane is not kept open after the command" "$(yes_if bash -c '! grep -q -- "--keep-open" "$1"' _ "$REX_LOG")"
check "AC3: copilot ran" "$([[ -f "$COPILOT_ARGV" ]] && echo 1 || echo 0)"
scratch="$(grep -o 'cd [^ ]*' "$mock/pane_cmd" | head -1 | cut -d' ' -f2- | tr -d '\\')"
check "AC3: pane cd's into a scratch folder" "$([[ -n "$scratch" && -d "$scratch" ]] && echo 1 || echo 0)"
case "$(cd "$scratch" 2>/dev/null && pwd -P)/" in "$(cd "$repo" && pwd -P)/"*) inside=1 ;; *) inside=0 ;; esac
check "AC3: scratch folder is outside the repo" "$([[ $inside -eq 0 ]] && echo 1 || echo 0)"
check "AC3: no worktree created" "$([[ ! -d "$repo/.worktrees" && $(git -C "$repo" worktree list | wc -l) -eq 1 ]] && echo 1 || echo 0)"

# AC4: the deny-list.
for d in 'shell(git commit:*)' 'shell(git push:*)' 'shell(git add:*)' 'shell(git reset:*)' 'shell(git checkout:*)' \
  'shell(npm:*)' 'shell(npx:*)' 'shell(psql:*)' 'shell(rex:*)' 'shell(ssh:*)' 'shell(gh pr:*)' 'shell(gh issue edit:*)' \
  'shell(gh label:*)' 'shell(gh api:*)' 'read(.env*)' 'read(**/.env*)'; do
  check "AC4: --deny-tool=$d" "$(yes_if has_arg "--deny-tool=$d")"
done
check "AC4: repo writes denied by path" "$(yes_if bash -c 'argv | grep -q "^--deny-tool=write(.*/\*\*)$"' _)"
check "AC4: repo is read-only via --add-dir" "$(yes_if bash -c 'argv | grep -x -A1 -- "--add-dir" | grep -q "^/"' _)"
check "AC4: the only allowed write is the scratch folder" "$(yes_if bash -c 'argv | grep -q "^--allow-tool=write(.*/\*\*)$"' _)"
check "AC4: gh issue comment is allowed" "$(yes_if has_arg '--allow-tool=shell(gh issue comment:*)')"
check "AC4: gh issue view is allowed" "$(yes_if has_arg '--allow-tool=shell(gh issue view:*)')"

# AC19: no blanket permission flags anywhere.
for f in --allow-all --yolo --allow-all-paths --allow-all-tools --allow-all-urls; do
  check "AC19: copilot argv has no $f" "$(yes_if bash -c '! argv | grep -qxF -- "$1"' _ "$f")"
done
check "AC19: temp dir access is disallowed" "$(yes_if has_arg --disallow-temp-dir)"
check "AC19: script and doc contain no blanket flags" \
  "$(yes_if bash -c '! grep -nE -e "--allow-all|--yolo" "$1" "$2"' _ "$ADVISOR" "$ROOT/docs/agents/advisor.md")"
check "AC19: argv carries no env values or tokens" "$(yes_if bash -c '! argv | grep -v "^--deny-tool=" | grep -qiE "token|password|secret|api[_-]?key|ghp_|sk-"' _)"

# AC14: models and effort per job.
check "AC14: strategy runs claude-fable-5.2" "$(yes_if bash -c 'argv | grep -x -A1 -- "--model" | grep -qx "claude-fable-5.2"' _)"
check "AC14: strategy runs at max" "$(yes_if bash -c 'argv | grep -x -A1 -- "--reasoning-effort" | grep -qx "max"' _)"
for job in growth research; do
  reset; adv start 42 "$job" --po-ok >/dev/null; run_pane >/dev/null
  check "AC14: $job runs claude-fable-5.2 at max" "$(yes_if bash -c 'argv | grep -x -A1 -- "--model" | grep -qx "claude-fable-5.2" && argv | grep -x -A1 -- "--reasoning-effort" | grep -qx max' _)"
done
reset; adv start 42 second-opinion --po-ok >/dev/null; run_pane >/dev/null
check "AC14: second-opinion runs gpt-6.3-astra at max" "$(yes_if bash -c 'argv | grep -x -A1 -- "--model" | grep -qx "gpt-6.3-astra" && argv | grep -x -A1 -- "--reasoning-effort" | grep -qx max' _)"

# AC14: one-session override is shown at start and applied.
reset
out="$(adv start 42 strategy --model claude-sonnet-5.5 --effort high)"
check "AC14: override shown in the ask" "$(yes_if grep -qF 'model claude-sonnet-5.5, effort high. OK?' <<< "$out")"
adv start 42 strategy --model claude-sonnet-5.5 --effort high --po-ok >/dev/null; run_pane >/dev/null
check "AC14: override applied" "$(yes_if bash -c 'argv | grep -x -A1 -- "--model" | grep -qx "claude-sonnet-5.5" && argv | grep -x -A1 -- "--reasoning-effort" | grep -qx high' _)"
reset
adv start 42 strategy --model 'x; rm -rf /' --po-ok >/dev/null; rc=$?
check "AC14: a hostile model value is refused" "$([[ $rc -ne 0 && $(splits) -eq 0 ]] && echo 1 || echo 0)"
adv start 42 strategy --effort turbo --po-ok >/dev/null; rc=$?
check "AC14: an unknown effort is refused" "$([[ $rc -ne 0 && $(splits) -eq 0 ]] && echo 1 || echo 0)"

# AC5: the brief tells the advisor the comment format; it is short and holds no secrets.
reset; adv start 42 research --po-ok >/dev/null; run_pane >/dev/null
brief="$(argv | grep -x -A200 -- '-i' | tail -n +2)"
check "AC5: brief gives the marker" "$(yes_if grep -qF '<!-- advisor: copilot -->' <<< "$brief")"
check "AC5: brief gives the heading" "$(yes_if grep -qF 'Advisor note (Copilot, not reviewed)' <<< "$brief")"
check "AC5: brief caps the note at 25 lines" "$(yes_if grep -q '25 lines' <<< "$brief")"
check "AC5: brief asks for a source or 'opinion' per claim" "$(yes_if grep -qi 'opinion' <<< "$brief")"
check "AC5: brief names issue 42" "$(yes_if grep -q '#42' <<< "$brief")"

finish
