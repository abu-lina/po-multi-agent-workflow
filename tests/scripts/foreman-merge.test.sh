#!/usr/bin/env bash
# Tests for #139: the foreman merges after the owner's checkpoint approval.
# Run directly: bash tests/scripts/foreman-merge.test.sh
# Everything runs in a throwaway repo with stub gh and scripts/lane; nothing real is merged.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# In .claude/hooks/: Claude Code refuses agent writes there, so a lane can't edit its copy to exit 0.
HOOK="$ROOT/.claude/hooks/merge-role-gate.sh"
GUARD="$ROOT/scripts/hooks/copilot-git-guard.sh"

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }

unset GIT_DIR GIT_WORK_TREE FOREMAN_AGENT FOREMAN_MODEL LANE_RUNNER
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd -P "$tmp" && pwd)"

# --- fixture: main checkout + one lane worktree ----------------------------------------------
bin="$tmp/bin"; log="$tmp/log"; mkdir -p "$bin" "$log"
export LOG_DIR="$log"
# gh: PR 9 belongs to the lane. $LOG_DIR/head moves the head, $LOG_DIR/mergeable sets mergeability,
# $LOG_DIR/merge_fails makes the merge fail. Every call is logged.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG_DIR/calls"
head="$(cat "$LOG_DIR/head" 2>/dev/null || echo aaa111)"
case "$*" in
  "pr view 9 --json headRefName"*) echo "feat/9139-x $head false" ;;
  "pr view 9 --json mergeable"*) cat "$LOG_DIR/mergeable" 2>/dev/null || echo MERGEABLE ;;
  "pr review 9 "*) ;;
  "pr merge 9 "*) [[ ! -e "$LOG_DIR/merge_fails" ]] || exit 1 ;;
  "api repos/{owner}/{repo}/pulls/9/reviews --jq "*) echo 77 ;;
  "api -X PUT repos/{owner}/{repo}/pulls/9/reviews/77/dismissals "*) ;;
  *) echo "gh stub: unexpected: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$bin/gh"

repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
mkdir -p "$repo/scripts"
cp "$ROOT/scripts/foreman" "$ROOT/scripts/lane.sh" "$repo/scripts/"
cat > "$repo/scripts/lane" <<'STUB'
#!/usr/bin/env bash
echo "lane $*" >> "$LOG_DIR/calls"
STUB
chmod +x "$repo/scripts/lane"
printf '.worktrees/\n' > "$repo/.gitignore"
git -C "$repo" add .gitignore scripts
git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m init
lane="$repo/.worktrees/9139-x"
git -C "$repo" worktree add -q "$lane" -b feat/9139-x
stamp="$(git -C "$lane" rev-parse --path-format=absolute --git-path verify-ok)"

reset() { rm -f "$log"/*; echo aaa111 > "$stamp"; }
merge() { (cd "${CWD:-$repo}" && PATH="$bin:$PATH" bash "$repo/scripts/foreman" merge "$@" 2>&1); }
calls() { cat "$log/calls" 2>/dev/null; }

# --- AC1: approve, squash-merge pinned to the reviewed head, lane done, summary ----------------
reset
out="$(merge 9 aaa111 --po-ok)"; rc=$?
c="$(calls)"
check "AC1: foreman merge succeeds after the owner's approval and clean reviews (rc=$rc)" \
  "$([[ $rc -eq 0 ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC1: the foreman approves the PR on GitHub" "$(yes_if grep -q '^gh pr review 9 --approve' <<<"$c")"
check "AC1: the foreman squash-merges pinned to the reviewed head" \
  "$(yes_if grep -qx 'gh pr merge 9 --squash --match-head-commit aaa111' <<<"$c")"
check "AC1: it never merges with --admin" "$(yes_if bash -c '! grep -q -- --admin <<<"$1"' _ "$c")"
line_of() { grep -nE "^$1" <<<"$c" | head -1 | cut -d: -f1; }
check "AC1: approve comes before merge, lane done after it" \
  "$(yes_if test "$(line_of 'gh pr review')" -lt "$(line_of 'gh pr merge')" -a "$(line_of 'gh pr merge')" -lt "$(line_of 'lane done')")"
check "AC1: the lane is cleaned up with scripts/lane done <issue>" "$(yes_if grep -qx 'lane done 9139' <<<"$c")"
check "AC1: the output asks for the merge summary (changed, found and fixed, not tested)" \
  "$(yes_if bash -c '[[ "$1" == *summary* && "$1" == *"not tested"* ]]' _ "$out")"
check "AC1: no command is left for the owner to run" "$(yes_if bash -c '[[ "$1" != *"owner runs"* && "$1" != *"The owner merges"* ]]' _ "$out")"

reset; touch "$log/merge_fails"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC1: a failed merge stops before lane done" \
  "$(yes_if test "$rc" -ne 0 -a -n "$(grep '^gh pr merge' "$log/calls" 2>/dev/null)" -a -z "$(grep '^lane done' "$log/calls" 2>/dev/null)")"
# The ruleset counts a leftover approval; a lane could then merge by a route the hook misses.
check "AC1: a failed merge dismisses the approval it just gave, and says so" \
  "$(yes_if test -n "$(grep '^gh api -X PUT repos/{owner}/{repo}/pulls/9/reviews/77/dismissals' "$log/calls" 2>/dev/null)" \
    -a -n "$(grep -i 'dismissed' <<<"$out")")"

# --- AC3: hard stops: no approval, no merge, and the owner is told why ------------------------
# refused <text>: the last run failed, approved and merged nothing, and its output names <text>.
refused() {
  [[ $rc -ne 0 && "$out" == *"$1"* ]] && ! grep -qE '^(gh pr (merge|review)|lane done)' "$log/calls" 2>/dev/null &&
    echo 1 || echo 0
}
reset
out="$(merge 9 aaa111)"; rc=$?
check "AC3: without the owner's approval (--po-ok) the foreman doesn't merge; lane text is never approval" "$(refused 'Lane #')"

reset; rm -f "$stamp"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: verify not run at the head: no merge, the refusal names verify" "$(refused verify)"
reset; echo ccc333 > "$stamp"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: verify green only at an older commit: no merge" "$(refused verify)"

reset; echo CONFLICTING > "$log/mergeable"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: a conflicting PR is not merged and the refusal says conflict" "$(refused conflict)"
reset; echo UNKNOWN > "$log/mergeable"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: unknown mergeability is not merged" "$(refused mergeab)"

reset; echo bbb222 > "$log/head"; echo bbb222 > "$stamp"
out="$(merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: head moved after the reviews: no approval, no merge" "$(refused 'head moved')"

reset
out="$(FOREMAN_AGENT=copilot merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: the Copilot foreman's merge refuses and points to the owner's one click in GitHub" "$(refused GitHub)"
reset
out="$(CWD="$lane" merge 9 aaa111 --po-ok)"; rc=$?
check "AC3: foreman merge run from a lane worktree refuses" "$(refused 'main checkout')"
reset
out="$(merge 9 'aaa;x' --po-ok)"; rc=$?
check "AC3: a malformed reviewed sha is refused" "$(refused sha)"

# --- AC3: scripts/verify leaves a stamp only when green on a clean tree ------------------------
vrepo="$tmp/vrepo"
git init -q --initial-branch=main "$vrepo"
mkdir -p "$vrepo/scripts"
cp "$ROOT/scripts/verify" "$vrepo/scripts/verify"
# Every suite verify runs becomes a stub that passes.
for f in $(grep -oE '^bash [^ ]+$' "$ROOT/scripts/verify" | cut -d' ' -f2); do
  mkdir -p "$vrepo/$(dirname "$f")"; echo 'exit 0' > "$vrepo/$f"
done
git -C "$vrepo" add scripts tests
git -C "$vrepo" -c user.name=t -c user.email=t@t commit -q -m init
vstamp="$(git -C "$vrepo" rev-parse --path-format=absolute --git-path verify-ok)"
vhead="$(git -C "$vrepo" rev-parse HEAD)"
(cd "$vrepo" && bash scripts/verify > /dev/null 2>&1)
check "AC3: green verify on a clean tree stamps the head commit" "$(yes_if test "$(cat "$vstamp" 2>/dev/null)" == "$vhead")"
# Each red case starts from an old stamp, which verify must remove.
echo "$vhead" > "$vstamp"; echo 'exit 1' > "$vrepo/scripts/lint-shell.sh"
(cd "$vrepo" && bash scripts/verify > /dev/null 2>&1)
check "AC3: red verify removes the stamp" "$(yes_if test ! -e "$vstamp")"
git -C "$vrepo" checkout -q -- scripts/lint-shell.sh
echo "$vhead" > "$vstamp"; echo 'exit 1' > "$vrepo/tests/scripts/verify-for-lanes.test.sh"
(cd "$vrepo" && bash scripts/verify > /dev/null 2>&1)
check "AC3: a failing suite leaves no stamp" "$(yes_if test ! -e "$vstamp")"
git -C "$vrepo" checkout -q -- tests/scripts/verify-for-lanes.test.sh
echo "$vhead" > "$vstamp"; echo '# local edit' >> "$vrepo/scripts/lint-shell.sh"
(cd "$vrepo" && bash scripts/verify > /dev/null 2>&1)
check "AC3: green verify with uncommitted changes leaves no stamp" "$(yes_if test ! -e "$vstamp")"

# --- AC2: only the Claude foreman may merge ---------------------------------------------------
hook() { # role-dir command -> exit code; stderr in $log/hook.err
  jq -n --arg c "$2" '{"tool_name":"Bash","tool_input":{"command":$c}}' |
    CLAUDE_PROJECT_DIR="$1" bash "$HOOK" > /dev/null 2> "$log/hook.err"
}
denied() { hook "$@"; [[ $? -eq 2 ]] && echo 1 || echo 0; }
allowed() { hook "$@"; [[ $? -eq 0 ]] && echo 1 || echo 0; }
for cmd in 'gh pr merge 9 --squash --match-head-commit aaa111' 'gh pr merge 9' 'gh -R o/r pr merge 9' \
  'gh pr -R o/r merge 9' 'cd /tmp && gh pr merge 9' 'bash -c "gh pr merge 9"' '/opt/homebrew/bin/gh pr merge 9' \
  'GH_TOKEN=x gh pr merge 9' 'gh api -X PUT repos/o/r/pulls/9/merge' \
  'gh api graphql -f query="mutation{mergePullRequest(input:{pullRequestId:1}){clientMutationId}}"' \
  'gh alias set m "pr merge"' 'scripts/foreman merge 9 aaa111 --po-ok' 'bash scripts/foreman merge 9 aaa111 --po-ok'; do
  check "AC2: a lane running '$cmd' is denied" "$(denied "$lane" "$cmd")"
done
check "AC2: the lane denial says only the Claude foreman merges" "$(yes_if grep -q 'Claude foreman' "$log/hook.err")"
for cmd in 'gh pr view 9' 'git status' 'gh pr create --draft --title x --body y' 'echo merge'; do
  check "AC2: a lane running '$cmd' is allowed" "$(allowed "$lane" "$cmd")"
done
check "AC2: the Copilot foreman (FOREMAN_AGENT=copilot) running gh pr merge is denied" \
  "$(FOREMAN_AGENT=copilot denied "$repo" 'gh pr merge 9 --squash --match-head-commit aaa111')"
check "AC2: the Copilot foreman running scripts/foreman merge is denied" \
  "$(FOREMAN_AGENT=copilot denied "$repo" 'scripts/foreman merge 9 aaa111 --po-ok')"
check "AC2: a Copilot payload is denied gh pr merge by the Copilot guard" \
  "$(jq -nc --arg c 'gh pr merge 9' '{"toolName":"bash","toolArgs":({"command":$c}|tojson)}' | bash "$GUARD" > /dev/null 2>&1
     [[ $? -eq 2 ]] && echo 1 || echo 0)"
check "AC2: the Claude foreman running gh pr merge pinned to a head is allowed" \
  "$(allowed "$repo" 'gh pr merge 9 --squash --match-head-commit aaa111')"
check "AC2: the Claude foreman running scripts/foreman merge is allowed" "$(allowed "$repo" 'scripts/foreman merge 9 aaa111 --po-ok')"
check "AC2: the Claude foreman's gh pr merge without --match-head-commit is denied" "$(denied "$repo" 'gh pr merge 9 --squash')"
check "AC2: the Claude foreman's gh pr merge --admin is denied" \
  "$(denied "$repo" 'gh pr merge 9 --squash --admin --match-head-commit aaa111')"
check "AC2: the Claude foreman's gh pr merge --auto is denied" \
  "$(denied "$repo" 'gh pr merge 9 --auto --squash --match-head-commit aaa111')"
check "AC2: the Claude foreman's gh api merge route is denied" "$(denied "$repo" 'gh api -X PUT repos/o/r/pulls/9/merge')"
check "AC2: outside a git repo the hook denies (role unknown)" "$(denied "$tmp" 'gh pr merge 9 --match-head-commit aaa111')"
s="$ROOT/.claude/settings.json"
check "AC2: settings.json no longer denies gh pr merge for every role" \
  "$(yes_if bash -c '! jq -e ".permissions.deny[] | select(startswith(\"Bash(gh pr merge\"))" "$1" > /dev/null' _ "$s")"
check "AC2: the role gate is a PreToolUse Bash hook in settings.json" \
  "$(yes_if bash -c 'jq -e ".hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command | select(contains(\"/.claude/hooks/merge-role-gate.sh\"))" "$1" > /dev/null' _ "$s")"
check "AC2: the hook is synced with settings.json (SYNC_FILES)" \
  "$(yes_if grep -qxF '  .claude/hooks/merge-role-gate.sh' "$ROOT/scripts/sync-workflow.sh")"
check "AC2: the hook lives only in .claude/hooks/, which agents can't write" \
  "$(yes_if test -f "$HOOK" -a ! -e "$ROOT/scripts/hooks/merge-role-gate.sh")"
check "AC2: scripts/foreman is synced, since foreman.md tells the foreman to run it" \
  "$(yes_if grep -qxF '  scripts/foreman' "$ROOT/scripts/sync-workflow.sh")"

# --- AC4: docs ---------------------------------------------------------------------------------
f="$ROOT/docs/agents/foreman.md"; a="$ROOT/AGENTS.md"
for d in "$f" "$a"; do
  n="${d#"$ROOT"/}"
  check "AC4: $n says the foreman merges after the owner's checkpoint approval" \
    "$(yes_if grep -qiE "foreman merges after the owner's checkpoint approval" "$d")"
  check "AC4: $n says releases still need the owner" "$(yes_if grep -qiE 'releases still need the owner' "$d")"
  check "AC4: $n no longer says the owner merges" "$(yes_if bash -c '! grep -qiE "the owner merges|foreman never merges" "$1"' _ "$d")"
done
for stop in 'verify' 'conflict' 'head moved' 'Lane #'; do
  check "AC4: foreman.md lists the hard stop: $stop" "$(yes_if bash -c 'grep -i "hard stop" -A8 "$1" | grep -qiF -- "$2"' _ "$f" "$stop")"
done
check "AC4: setup-decisions.md records the decision (#139)" \
  "$(yes_if grep -qF '#139' "$ROOT/docs/agents/setup-decisions.md")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
