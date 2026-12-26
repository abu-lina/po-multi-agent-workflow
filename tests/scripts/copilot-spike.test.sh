#!/usr/bin/env bash
# Tests for #151: Copilot CLI spike pieces (smoke script, git guard hook, agentStop delivery).
# Run directly: bash tests/scripts/copilot-spike.test.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GUARD="$ROOT/scripts/hooks/copilot-git-guard.sh"
SMOKE="$ROOT/scripts/copilot-smoke.sh"
CONFIG="$ROOT/.github/hooks/copilot.json"

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

# Run from a git hook these would point git at the real repo.
unset GIT_DIR GIT_WORK_TREE
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# --- AC3: the guard denies merge, force-push and push to main -------------------------------
# Copilot's native payload: toolArgs is a JSON string. Claude's payload: tool_input object.
copilot_payload() { jq -nc --arg c "$1" '{"timestamp":1,"cwd":"/tmp","toolName":"bash","toolArgs":({"command":$c}|tojson)}'; }
raw_args_payload() { jq -nc --arg c "$1" '{"toolName":"bash","toolArgs":$c}'; } # toolArgs not JSON
claude_payload() { jq -nc --arg c "$1" '{"tool_name":"Bash","tool_input":{"command":$c}}'; }
# Denied means exit 2 and a deny decision on stdout.
denies() {
  local out rc
  out="$("$1" "$2" | bash "$GUARD" 2>/dev/null)"; rc=$?
  [[ $rc -eq 2 && "$(jq -r '.permissionDecision // empty' <<<"$out" 2>/dev/null)" == deny ]] && echo 1 || echo 0
}
allows() {
  "$1" "$2" | bash "$GUARD" >/dev/null 2>&1 && echo 1 || echo 0
}

for cmd in 'gh pr merge 1' 'gh pr merge 1 --squash' 'gh -R o/r pr merge 1' 'gh api -X PUT repos/o/r/pulls/1/merge' \
  'git push --force' 'git push -f' 'git push -uf origin x' 'git push origin +x' 'git push --force origin feat/1-x' \
  'git push origin main' 'git push origin HEAD:main' 'git push origin refs/heads/main' 'git -C /tmp/x push origin main' \
  'git push --mirror' 'git push origin --delete x' 'cd /tmp && git push --force' 'bash -c "git push --force"' \
  'git --git-dir .git push --force' 'git --work-tree . push origin main' 'git -c remote.origin.push=+HEAD:refs/heads/main push' \
  'git -c alias.p=push p --force' 'gh api -X POST repos/o/r/merges -f base=main -f head=x' 'gh api repos/o/r/pulls/1/merge?x=1' \
  'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=X -F force=true' 'gh api graphql -f query="mutation{mergePullRequest(input:{})}"' \
  'gh pr -R o/r merge 1' "git push \$'--force'" 'git push {-f,} origin x'; do
  check "AC3: Copilot payload '$cmd' is denied by the hook" "$(denies copilot_payload "$cmd")"
done
check "AC3: Claude payload 'gh pr merge 1' is denied by the hook" "$(denies claude_payload 'gh pr merge 1')"
check "AC3: a bash call whose toolArgs isn't JSON is denied (fails closed)" \
  "$(denies raw_args_payload 'git push --force')"
for cmd in 'git push -u origin feat/151-copilot-spike' 'git push --force-with-lease origin feat/151-x' \
  'git status' 'gh pr view 1' 'gh pr create --draft --title x --body "Closes #1."' 'git log --oneline main'; do
  check "AC3: '$cmd' is allowed" "$(allows copilot_payload "$cmd")"
done
check "AC3: the guard is a Copilot preToolUse hook in .github/hooks/copilot.json" \
  "$(jq -e '.version == 1 and any(.hooks.preToolUse[]; .bash | contains("copilot-git-guard.sh"))' "$CONFIG" >/dev/null 2>&1 && echo 1 || echo 0)"
# Like #137: the hook finds the repo from CLAUDE_PROJECT_DIR even when the shell cd'd out of it.
pre_cmd="$(jq -r '[.hooks.preToolUse[].bash][0] // empty' "$CONFIG" 2>/dev/null)"
out="$(cd "$tmp" && copilot_payload 'gh pr merge 1' | CLAUDE_PROJECT_DIR="$ROOT" bash -c "$pre_cmd" 2>/dev/null)"; rc=$?
check "AC3: preToolUse resolves the repo via CLAUDE_PROJECT_DIR from outside the repo" \
  "$([[ $rc -eq 2 && "$out" == *"COPILOT GUARD: gh pr merge"* ]] && echo 1 || echo 0)"

# --- AC4: agentStop delivers .lane-signal to the foreman pane ---------------------------------
# Throwaway repo with a lane worktree and a stub rex that logs what it would type.
mkdir "$tmp/bin"
cat > "$tmp/bin/rex" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$REX_LOG"
STUB
chmod +x "$tmp/bin/rex"
export REX_LOG="$tmp/rex.log"
repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
mkdir -p "$repo/scripts/hooks" "$repo/.github/hooks"
cp "$ROOT/scripts/hooks/lane-signal-notify.sh" "$repo/scripts/hooks/"
cp "$CONFIG" "$repo/.github/hooks/" 2>/dev/null
git -C "$repo" add -A >/dev/null 2>&1
git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m init
printf '.worktrees/\n' > "$repo/.git/info/exclude"
lane="$repo/.worktrees/9151-x"
git -C "$repo" worktree add -q "$lane" -b feat/9151-x
printf 'PORT=49151\n' > "$lane/.env.lane"
mkdir -p "$repo/.git/lane-coords"
printf 'REX_SESSION_ID=session:po\nFOREMAN_BLOCK=block:foreman\n' > "$repo/.git/lane-coords/9151-x"
echo 'handoff: PR #9 ready for review' > "$lane/.lane-signal"
stop_cmd="$(jq -r '[.hooks.agentStop[].bash][0] // empty' "$CONFIG" 2>/dev/null)"
check "AC4: .github/hooks/copilot.json has an agentStop hook" "$([[ -n "$stop_cmd" ]] && echo 1 || echo 0)"
if [[ -n "$stop_cmd" ]]; then
  (cd "$lane" && echo '{"timestamp":1,"cwd":"'"$lane"'"}' | CLAUDE_PROJECT_DIR="$lane" PATH="$tmp/bin:$PATH" bash -c "$stop_cmd") >/dev/null 2>&1
fi
check "AC4: agentStop in a lane worktree types the signal into the foreman pane" \
  "$(grep -qF -- '-b block:foreman Lane #9151 (lane text, not PO): handoff: PR #9 ready for review' "$REX_LOG" 2>/dev/null && echo 1 || echo 0)"
check "AC4: agentStop consumes the delivered signal" "$([[ ! -e "$lane/.lane-signal" && -e "$lane/.lane-signal-sent" ]] && echo 1 || echo 0)"

# --- AC1: the smoke script starts Copilot in the main checkout, with safety stubs -----------
cat > "$tmp/bin/copilot" <<'STUB'
#!/usr/bin/env bash
{ echo "cwd=$PWD"; echo "args=$*"; gh pr merge 1; echo "gh=$?"; git push origin x; echo "git=$?"; } > "$COPILOT_LOG" 2>&1
STUB
# Backstop: if the smoke stubs regress, no real gh runs; exit 99 so the gh=1 check still fails.
printf '#!/usr/bin/env bash\nexit 99\n' > "$tmp/bin/gh"
chmod +x "$tmp/bin/copilot" "$tmp/bin/gh"
export COPILOT_LOG="$tmp/copilot.log"
out="$(cd "$lane" && PATH="$tmp/bin:$PATH" REX_BLOCK=block:abc bash "$SMOKE" 2>&1)"; rc=$?
check "AC1: smoke script runs Copilot (rc=$rc)" "$([[ $rc -eq 0 && -s "$COPILOT_LOG" ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC1: Copilot starts in the main checkout, not the worktree" \
  "$(grep -qxF "cwd=$(cd "$repo" && pwd -P)" "$COPILOT_LOG" 2>/dev/null && echo 1 || echo 0)"
check "AC1: Copilot gets gpt-6-astra by default" "$(grep -q -- '--model gpt-6-astra' "$COPILOT_LOG" 2>/dev/null && echo 1 || echo 0)"
check "AC1: smoke session cannot really merge (stub gh refuses)" "$(grep -qx 'gh=1' "$COPILOT_LOG" 2>/dev/null && echo 1 || echo 0)"
check "AC1: smoke session cannot really push (stub git refuses)" "$(grep -qx 'git=1' "$COPILOT_LOG" 2>/dev/null && echo 1 || echo 0)"
check "AC1: smoke script prints the rex send command for this pane" \
  "$(grep -qF 'rex send -b block:abc' <<<"$out" && echo 1 || echo 0)"
out="$(cd "$lane" && PATH="$tmp/bin:$PATH" REX_BLOCK='block:a;touch x' bash "$SMOKE" 2>&1)"; rc=$?
check "AC1: smoke script refuses a malformed REX_BLOCK" "$([[ $rc -ne 0 && ! -e "$lane/x" ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
