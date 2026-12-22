#!/usr/bin/env bash
# Tests for uflow #1215/#1222 advisor scratch folder, permission flags, isolation and models (AC3, AC4, AC5, AC14, AC19, #1222 AC6, AC8).
# Run directly: bash scripts/test-advisor-permissions.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

# The scratch folder of the open advisor (it lives until finish or clear, so tests read it directly).
scratch_of() { local f; f="$(find "$ADVISOR_HOME" -path '*/open/env' | head -1)"; grep -m1 '^SCRATCH=' "$f" | cut -d= -f2-; }

reset
adv start 42 strategy --po-ok >/dev/null
scratch="$(scratch_of)"
[[ -f "$COPILOT_ARGV" ]] || { echo "FAIL: copilot never ran"; exit 1; }
home="$(cd "$ADVISOR_HOME/copilot-home" && pwd -P)"

# AC3: scratch folder outside the repo, no worktree, no pane.
check "AC3: no rex split (no pane)" "$([[ $(splits) -eq 0 ]] && echo 1 || echo 0)"
case "$(cd "$scratch" 2>/dev/null && pwd -P)/" in "$(cd "$repo" && pwd -P)/"*) inside=1 ;; *) inside=0 ;; esac
check "AC3: copilot's working directory is a scratch folder that exists and is outside the repo" "$([[ -d "$scratch" && $inside -eq 0 ]] && grep -qx "PWD=$scratch" "$COPILOT_ENV" && echo 1 || echo 0)"
check "AC3: no worktree created" "$([[ ! -d "$repo/.worktrees" && $(git -C "$repo" worktree list | wc -l) -eq 1 ]] && echo 1 || echo 0)"
# The write rule needs the physical path: a symlinked path (macOS /tmp, /var) doesn't match and even note.md is denied.
check "write rule: the scratch path in the flag is physical (pwd -P) and is the one in the allow rule" "$([[ "$scratch" == "$(cd "$(dirname "$scratch")" && pwd -P)/$(basename "$scratch")" && "$(argv | grep '^--allow-tool=write')" == "--allow-tool=write($scratch/note.md)" ]] && echo 1 || echo 0)"

# Security: Copilot gets no git, no gh, no repo root, no credentials.
allow="$(argv | grep '^--allow-tool=')"
check "sec: the only allowed tool is writing note.md (no shell at all)" "$([[ "$allow" == "--allow-tool=write($scratch/note.md)" ]] && echo 1 || echo 0)"
check "sec: git and gh are denied outright" "$(yes_if bash -c 'has_arg "--deny-tool=shell(git:*)" && has_arg "--deny-tool=shell(gh:*)"' _)"
check "sec: the repo root is not given to Copilot (no --add-dir)" "$(yes_if absent_in '--add-dir' <(argv; echo x))"
check "sec: copilot runs under env -i" "$(yes_if grep -q 'env -i' "$ADVISOR")"
check "sec: foreman secrets don't reach Copilot's environment" "$(yes_if absent_in 'SECRET_CANARY|GH_TOKEN|GITHUB_TOKEN' "$COPILOT_ENV")"
check "sec: environment is HOME, PATH, TERM, LANG, COPILOT_HOME (+ shell-set PWD, SHLVL, _, OLDPWD)" \
  "$([[ -z "$(cut -d= -f1 "$COPILOT_ENV" | grep -vxE 'HOME|PATH|TERM|LANG|COPILOT_HOME|PWD|SHLVL|_|OLDPWD')" ]] && echo 1 || echo 0)"
check "sec: HOME is the scratch folder, so ~ points at nothing real" "$(yes_if grep -qx "HOME=$scratch" "$COPILOT_ENV")"
check "sec: COPILOT_HOME is the persistent advisor home (physical path), outside the scratch folder" "$([[ "$scratch" != "$home"/* ]] && grep -qx "COPILOT_HOME=$home" "$COPILOT_ENV" && echo 1 || echo 0)"
check "sec: the persistent home is mode 700 and so is the advisor folder" "$([[ "$(stat -f %Lp "$home" 2>/dev/null || stat -c %a "$home")" == 700 && "$(stat -f %Lp "$ADVISOR_HOME" 2>/dev/null || stat -c %a "$ADVISOR_HOME")" == 700 ]] && echo 1 || echo 0)"
for f in --disable-builtin-mcps --no-custom-instructions --disallow-temp-dir --no-ask-user --deny-tool=github-mcp-server --deny-tool=memory; do
  check "sec: copilot gets $f" "$(yes_if has_arg "$f")"
done
check "sec: available-tools is exactly view, rg, glob, web_fetch, create, apply_patch (one writer per model family)" "$([[ "$(argv | grep '^--available-tools')" == "--available-tools=view,rg,glob,web_fetch,create,apply_patch" ]] && echo 1 || echo 0)"
check "sec: no bash, edit, sql, task, skill, agent or MCP tool is available" "$(yes_if absent_in 'bash|edit|sql|task|skill|agent|github-mcp|rea-' <(argv | grep '^--available-tools'; echo x))"
check "sec: the login and session home can't be read or written" "$(yes_if bash -c 'has_arg "--deny-tool=read('"$home"'/**)" && has_arg "--deny-tool=write('"$home"'/**)"' _)"
check "sec: snapshot has tracked files" "$([[ -f "$scratch/repo/README.md" ]] && echo 1 || echo 0)"
check "sec: snapshot has no untracked .env.local" "$([[ ! -e "$scratch/repo/.env.local" ]] && echo 1 || echo 0)"
check "sec: the script wrote the issue into scratch (gh ran in the script)" "$([[ -s "$scratch/issue.json" ]] && grep -q '^issue view 42 -R acme/proj' "$GH_LOG" && echo 1 || echo 0)"
check "sec: scratch folder is mode 700" "$([[ "$(stat -f %Lp "$scratch" 2>/dev/null || stat -c %a "$scratch")" == 700 ]] && echo 1 || echo 0)"

# AC6 (#1222): headless means unlisted tools are denied, not prompted. No tool is ever approved by a flag except these.
check "AC6: no blanket-permission flag in the copilot argv" "$(yes_if bash -c '! has_arg --allow-all && ! has_arg --yolo && ! has_arg --allow-all-paths && ! has_arg --allow-all-tools' _)"
check "AC6: the only allow-tool entry is the note.md write, so bash, edit and other writes are denied" "$([[ $(argv | grep -c '^--allow-tool=') -eq 1 ]] && echo 1 || echo 0)"
# web_fetch for all URLs is a PO decision (#1222): headless runs can't ask per URL. The flag appears once, and nowhere else.
check "PO decision: web_fetch may reach any URL (--allow-all-urls), once" "$([[ $(argv | grep -cx -- '--allow-all-urls') -eq 1 ]] && echo 1 || echo 0)"
check "PO decision: loopback and the cloud metadata address stay denied" "$(yes_if bash -c 'has_arg --deny-url=localhost && has_arg --deny-url=127.0.0.1 && has_arg --deny-url=169.254.169.254' _)"

# Tracked symlinks are removed from the snapshot; proxy variables pass through env -i when set.
adv clear 42 >/dev/null
reset; ln -s /etc/hosts "$repo/link"; git -C "$repo" add link; git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m link
adv start 42 strategy --po-ok >/dev/null
sc2="$(scratch_of)"
check "sec: a tracked symlink is not in the snapshot" "$([[ ! -e "$sc2/repo/link" && ! -L "$sc2/repo/link" && -f "$sc2/repo/README.md" ]] && echo 1 || echo 0)"
git -C "$repo" reset -q --hard HEAD~1
reset; (cd "$repo" && HTTPS_PROXY=http://proxy.example:8080 PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1)
check "sec: HTTPS_PROXY survives env -i when set" "$(yes_if grep -qx 'HTTPS_PROXY=http://proxy.example:8080' "$COPILOT_ENV")"

# AC4: the deny-list.
reset; adv start 42 strategy --po-ok >/dev/null; scratch="$(scratch_of)"
miss=""
for d in 'shell(npm:*)' 'shell(npx:*)' 'shell(psql:*)' 'shell(rex:*)' 'shell(ssh:*)' 'shell(curl:*)' 'shell(env:*)' 'read(.env*)' 'read(**/.env*)' 'write(.env*)' "write($scratch/repo/**)"; do
  has_arg "--deny-tool=$d" || miss="$miss $d"
done
check "AC4: deny-list has npm npx psql rex ssh curl env, .env* read/write, repo copy writes (missing:${miss:- none})" "$([[ -z "$miss" ]] && echo 1 || echo 0)"

# AC19: no blanket permission flags, no credentials in the argv, in the script or the doc.
for f in --allow-all --yolo --allow-all-paths --allow-all-tools; do
  check "AC19: copilot argv has no $f" "$(yes_if bash -c '! has_arg "$1"' _ "$f")"
done
check "AC19: the script has no blanket flag in code (comments may name them; --allow-all-urls is the PO decision)" "$(yes_if bash -c '! grep -vE "^[[:space:]]*#" "$1" | grep -qE -e "--yolo|--allow-all([^-]|$)|--allow-all-(paths|tools)"' _ "$ADVISOR")"
check "AC19: argv carries no env values or tokens" "$(yes_if absent_in 'ghp_|(^|[^a-z])sk-|must-not-reach|api[_-]?key=' <(argv | grep -v '^--deny-tool='; echo x))"

# AC14: models and effort per job, and the one-session override.
check "AC14: strategy runs claude-fable-5.2 at max" "$([[ "$(arg_after --model)" == claude-fable-5.2 && "$(arg_after --reasoning-effort)" == max ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
for job in growth research second-opinion; do
  reset; adv start 42 "$job" --po-ok >/dev/null
  want=claude-fable-5.2; [[ "$job" == second-opinion ]] && want=gpt-6.3-astra
  check "AC14: $job runs $want at max" "$([[ "$(arg_after --model)" == "$want" && "$(arg_after --reasoning-effort)" == max ]] && echo 1 || echo 0)"
  adv clear 42 >/dev/null
done
reset
check "AC14: override shown in the ask" "$(yes_if grep -qF 'model claude-sonnet-5.5, effort high. OK?' <<< "$(adv start 42 strategy --model claude-sonnet-5.5 --effort high)")"
adv start 42 strategy --model claude-sonnet-5.5 --effort high --po-ok >/dev/null
check "AC14: override applied" "$([[ "$(arg_after --model)" == claude-sonnet-5.5 && "$(arg_after --reasoning-effort)" == high ]] && echo 1 || echo 0)"
adv ask 42 q >/dev/null
check "AC14: ask keeps the session's model and effort" "$([[ "$(arg_after --model)" == claude-sonnet-5.5 && "$(arg_after --reasoning-effort)" == high ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null

# AC5: the brief tells the advisor the note format; it has no gh instructions.
reset; adv start 42 strategy --po-ok >/dev/null
brief="$(argv | sed -n '/^--prompt=/,$p')"
check "AC5: brief gives the marker, the heading, 23 lines and 'opinion'" \
  "$(yes_if bash -c 'grep -qF "<!-- advisor: copilot -->" <<< "$1" && grep -qF "Advisor note (Copilot, not reviewed)" <<< "$1" && grep -q "23 lines" <<< "$1" && grep -q opinion <<< "$1"' _ "$brief")"
check "AC5: brief asks for repo-relative paths and names view, rg and glob" "$(yes_if bash -c 'grep -q "repo-relative" <<< "$1" && grep -q "view, rg and glob" <<< "$1"' _ "$brief")"
check "AC5: brief says the script posts, not the advisor, and that the foreman relays the PO's questions" "$(yes_if bash -c 'grep -q "script posts" <<< "$1" && grep -q "foreman" <<< "$1"' _ "$brief")"
check "AC5: brief no longer mentions /exit or a pane" "$(yes_if bash -c '! grep -qE "/exit|pane" <<< "$1"' _ "$brief")"
adv clear 42 >/dev/null

mkdir -p "$T/real"; ln -s "$T/real" "$T/linkhome"
reset; ADVISOR_HOME="$T/linkhome/h" adv login >/dev/null; ADVISOR_HOME="$T/linkhome/h" adv start 42 strategy --po-ok >/dev/null
sc5="$(grep -m1 '^SCRATCH=' "$(find "$T/real" -path '*/open/env' | head -1)" | cut -d= -f2-)"
check "write rule: an ADVISOR_HOME reached through a symlink still gives a physical scratch path" "$([[ "$sc5" == "$(cd "$T/real" && pwd -P)"/* ]] && echo 1 || echo 0)"
check "write rule: and a physical persistent home in COPILOT_HOME" "$(yes_if grep -qx "COPILOT_HOME=$(cd "$T/real" && pwd -P)/h/copilot-home" "$COPILOT_ENV")"
ADVISOR_HOME="$T/linkhome/h" adv clear 42 >/dev/null

finish
