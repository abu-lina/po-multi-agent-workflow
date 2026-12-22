#!/usr/bin/env bash
# Tests for uflow #1215 advisor pane, permission flags, isolation and models (AC3, AC4, AC5, AC14, AC19).
# Run directly: bash scripts/test-advisor-permissions.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

reset
adv start 42 strategy --po-ok >/dev/null
# The pane deletes the scratch folder when it ends, so keep a copy to inspect.
scratch="$(grep -o 'cd [^ ]*' "$mock/pane_cmd" | head -1 | cut -d' ' -f2- | tr -d '\\')"
snap="$T/snap"; cp -R "$scratch" "$snap"
run_pane >/dev/null
[[ -f "$COPILOT_ARGV" ]] || { echo "FAIL: copilot never ran"; exit 1; }

# AC3: pane label, scratch folder outside the repo, no worktree.
check "AC3: rex split labels the pane advisor-42-strategy" "$(yes_if grep -q '^split .*--label advisor-42-strategy' "$REX_LOG")"
check "AC3: pane is not kept open" "$(yes_if absent_in '--keep-open' "$REX_LOG")"
case "$(cd "$scratch" 2>/dev/null && pwd -P)/" in "$(cd "$repo" && pwd -P)/"*) inside=1 ;; *) inside=0 ;; esac
check "AC3: pane cd's into a scratch folder that exists and is outside the repo" "$([[ -d "$snap" && $inside -eq 0 ]] && echo 1 || echo 0)"
check "AC3: no worktree created" "$([[ ! -d "$repo/.worktrees" && $(git -C "$repo" worktree list | wc -l) -eq 1 ]] && echo 1 || echo 0)"
# The write rule needs the physical path: a symlinked path (macOS /tmp, /var) doesn't match and even note.md is denied.
check "write rule: the scratch path in the flag is physical (pwd -P) and is the one in the allow rule" "$([[ "$scratch" == "$(cd "$(dirname "$scratch")" && pwd -P)/$(basename "$scratch")" && "$(argv | grep '^--allow-tool=write')" == "--allow-tool=write($scratch/note.md)" ]] && echo 1 || echo 0)"

# Security: Copilot gets no git, no gh, no repo root, no credentials.
allow="$(argv | grep '^--allow-tool=')"
check "sec: the only allowed tool is writing note.md (no shell at all)" "$([[ "$allow" == "--allow-tool=write($scratch/note.md)" ]] && echo 1 || echo 0)"
check "sec: no git or gh in any allow entry" "$(yes_if absent_in 'shell\((git|gh)' <(printf '%s\nx\n' "$allow"))"
check "sec: git and gh are denied outright" "$(yes_if bash -c 'has_arg "--deny-tool=shell(git:*)" && has_arg "--deny-tool=shell(gh:*)"' _)"
check "sec: the repo root is not given to Copilot (no --add-dir)" "$(yes_if absent_in '--add-dir' <(argv; echo x))"
check "sec: pane runs Copilot under env -i" "$(yes_if grep -q 'env -i ' "$mock/pane_cmd")"
check "sec: foreman secrets don't reach Copilot's environment" "$(yes_if absent_in 'SECRET_CANARY|GH_TOKEN|GITHUB_TOKEN' "$COPILOT_ENV")"
check "sec: environment is HOME, PATH, TERM, LANG, COPILOT_HOME (+ shell-set PWD, SHLVL, _, OLDPWD)" \
  "$([[ -z "$(cut -d= -f1 "$COPILOT_ENV" | grep -vxE 'HOME|PATH|TERM|LANG|COPILOT_HOME|PWD|SHLVL|_|OLDPWD')" ]] && echo 1 || echo 0)"
check "sec: HOME is the scratch folder, so ~ points at nothing real" "$(yes_if grep -qx "HOME=$scratch" "$COPILOT_ENV")"
check "sec: COPILOT_HOME is fresh inside scratch" "$(yes_if grep -qx "COPILOT_HOME=$scratch/copilot-home" "$COPILOT_ENV")"
for f in --disable-builtin-mcps --no-custom-instructions --disallow-temp-dir --deny-tool=github-mcp-server --deny-tool=memory; do
  check "sec: copilot gets $f" "$(yes_if has_arg "$f")"
done
check "sec: available-tools is exactly view, rg, glob, web_fetch, create, apply_patch (one writer per model family)" "$([[ "$(argv | grep '^--available-tools')" == "--available-tools=view,rg,glob,web_fetch,create,apply_patch" ]] && echo 1 || echo 0)"
check "sec: no bash, apply_patch, sql, task or MCP tool is available" "$(yes_if absent_in 'bash|edit|sql|task|skill|agent|github-mcp|rea-' <(argv | grep '^--available-tools'; echo x))"
check "sec: the login folder under copilot-home can't be read" "$(yes_if has_arg "--deny-tool=read($scratch/copilot-home/**)")"
check "sec: snapshot has tracked files" "$([[ -f "$snap/repo/README.md" ]] && echo 1 || echo 0)"
check "sec: snapshot has no untracked .env.local" "$([[ ! -e "$snap/repo/.env.local" ]] && echo 1 || echo 0)"
check "sec: the script wrote the issue into scratch (gh ran in the script)" "$([[ -s "$snap/issue.json" ]] && grep -q '^issue view 42 -R acme/proj' "$GH_LOG" && echo 1 || echo 0)"
check "sec: state dir is 700" "$([[ "$(stat -f %Lp "$ADVISOR_HOME" 2>/dev/null || stat -c %a "$ADVISOR_HOME")" == 700 ]] && echo 1 || echo 0)"

# Tracked symlinks are removed from the snapshot; proxy variables pass through env -i when set.
reset; ln -s /etc/hosts "$repo/link"; git -C "$repo" add link; git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m link
adv start 42 strategy --po-ok >/dev/null
sc2="$(grep -o 'cd [^ ]*' "$mock/pane_cmd" | head -1 | cut -d' ' -f2- | tr -d '\\')"
check "sec: a tracked symlink is not in the snapshot" "$([[ ! -e "$sc2/repo/link" && ! -L "$sc2/repo/link" && -f "$sc2/repo/README.md" ]] && echo 1 || echo 0)"
run_pane >/dev/null
git -C "$repo" reset -q --hard HEAD~1
reset; HTTPS_PROXY=http://proxy.example:8080 adv start 42 strategy --po-ok >/dev/null; HTTPS_PROXY=http://proxy.example:8080 bash -c 'cd "$1" && PATH="$2:$PATH" bash "$3" start 0 x' _ "$repo" "$bin" "$ADVISOR" >/dev/null 2>&1
reset; (cd "$repo" && HTTPS_PROXY=http://proxy.example:8080 PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1); run_pane >/dev/null
check "sec: HTTPS_PROXY survives env -i when set" "$(yes_if grep -qx 'HTTPS_PROXY=http://proxy.example:8080' "$COPILOT_ENV")"
reset; adv start 42 strategy --po-ok >/dev/null; run_pane >/dev/null

# AC4: the deny-list. (scratch paths are unique per run, so re-read it from the last pane command)
scratch="$(grep -o 'cd [^ ]*' "$mock/pane_cmd" | head -1 | cut -d' ' -f2- | tr -d '\\')"
miss=""
for d in 'shell(npm:*)' 'shell(npx:*)' 'shell(psql:*)' 'shell(rex:*)' 'shell(ssh:*)' 'shell(curl:*)' 'shell(env:*)' 'read(.env*)' 'read(**/.env*)' 'write(.env*)' "write($scratch/repo/**)"; do
  has_arg "--deny-tool=$d" || miss="$miss $d"
done
check "AC4: deny-list has npm npx psql rex ssh curl env, .env* read/write, repo copy writes (missing:${miss:- none})" "$([[ -z "$miss" ]] && echo 1 || echo 0)"

# AC19: no blanket permission flags, no credentials in the argv, in the script or the doc.
for f in --allow-all --yolo --allow-all-paths --allow-all-tools --allow-all-urls; do
  check "AC19: copilot argv has no $f" "$(yes_if bash -c '! has_arg "$1"' _ "$f")"
done
check "AC19: script and doc contain no blanket flags" "$([[ -f "$ROOT/docs/agents/advisor.md" ]] && yes_if bash -c '! grep -qE -e "--allow-all|--yolo" "$1" "$2"' _ "$ADVISOR" "$ROOT/docs/agents/advisor.md")"
check "AC19: argv carries no env values or tokens" "$(yes_if absent_in 'ghp_|sk-|must-not-reach|api[_-]?key=' <(argv | grep -v '^--deny-tool='; echo x))"

# AC14: models and effort per job, and the one-session override.
check "AC14: strategy runs claude-fable-5.2 at max" "$([[ "$(arg_after --model)" == claude-fable-5.2 && "$(arg_after --reasoning-effort)" == max ]] && echo 1 || echo 0)"
for job in growth research second-opinion; do
  reset; adv start 42 "$job" --po-ok >/dev/null; run_pane >/dev/null
  want=claude-fable-5.2; [[ "$job" == second-opinion ]] && want=gpt-6.3-astra
  check "AC14: $job runs $want at max" "$([[ "$(arg_after --model)" == "$want" && "$(arg_after --reasoning-effort)" == max ]] && echo 1 || echo 0)"
done
reset
check "AC14: override shown in the ask" "$(yes_if grep -qF 'model claude-sonnet-5.5, effort high. OK?' <<< "$(adv start 42 strategy --model claude-sonnet-5.5 --effort high)")"
adv start 42 strategy --model claude-sonnet-5.5 --effort high --po-ok >/dev/null; run_pane >/dev/null
check "AC14: override applied" "$([[ "$(arg_after --model)" == claude-sonnet-5.5 && "$(arg_after --reasoning-effort)" == high ]] && echo 1 || echo 0)"

# AC5: the brief tells the advisor the note format; it has no gh instructions.
brief="$(argv | grep -x -A200 -- '-i' | tail -n +2)"
check "AC5: brief gives the marker, the heading, 25 lines and 'opinion'" \
  "$(yes_if bash -c 'grep -qF "<!-- advisor: copilot -->" <<< "$1" && grep -qF "Advisor note (Copilot, not reviewed)" <<< "$1" && grep -q "25 lines" <<< "$1" && grep -q opinion <<< "$1"' _ "$brief")"
check "AC5: brief asks for repo-relative paths and names view, rg and glob" "$(yes_if bash -c 'grep -q "repo-relative" <<< "$1" && grep -q "view, rg and glob" <<< "$1"' _ "$brief")"
check "AC5: brief says the script posts, not the advisor" "$(yes_if grep -q 'script posts' <<< "$brief")"

mkdir -p "$T/real"; ln -s "$T/real" "$T/linkhome"
reset; ADVISOR_HOME="$T/linkhome/h" adv start 42 strategy --po-ok >/dev/null
sc5="$(grep -o 'cd [^ ]*' "$mock/pane_cmd" | head -1 | cut -d' ' -f2- | tr -d '\\')"
check "write rule: an ADVISOR_HOME reached through a symlink still gives a physical scratch path" "$([[ "$sc5" == "$(cd "$T/real" && pwd -P)"/* ]] && echo 1 || echo 0)"
reset; adv start 42 strategy --po-ok >/dev/null; run_pane >/dev/null

finish
