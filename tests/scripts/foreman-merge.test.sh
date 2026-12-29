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

# Staging (until the owner moves them into .claude/hooks/): test the staged gate and lib in the
# final layout. Remove this block once scripts/hooks/lib/ is gone.
if [[ -f "$ROOT/scripts/hooks/lib/gh-git-scan.sh" ]]; then
  mkdir -p "$tmp/stage/scripts/hooks" "$tmp/stage/.claude/hooks/lib"
  cp "$ROOT/scripts/hooks/merge-role-gate.sh" "$tmp/stage/.claude/hooks/"
  cp "$ROOT/scripts/hooks/lib/gh-git-scan.sh" "$tmp/stage/.claude/hooks/lib/"
  cp "$GUARD" "$tmp/stage/scripts/hooks/"
  HOOK="$tmp/stage/.claude/hooks/merge-role-gate.sh" GUARD="$tmp/stage/scripts/hooks/copilot-git-guard.sh"
fi

# --- fixture: main checkout + one lane worktree with real commits ------------------------------
bin="$tmp/bin"; log="$tmp/log"; mkdir -p "$bin" "$log"
export LOG_DIR="$log"
# gh: PR 9 belongs to the lane; its head is $LOG_DIR/head. Flag files: mergeable, draft,
# approve_fails, merge_fails, dismiss_fails. Every call is logged.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG_DIR/calls"
case "$*" in
  "pr view 9 --json headRefName"*) echo "feat/9139-x $(cat "$LOG_DIR/head") false" ;;
  "pr view 9 --json isDraft"*) cat "$LOG_DIR/draft" 2>/dev/null || echo false ;;
  "pr view 9 --json mergeable"*) cat "$LOG_DIR/mergeable" 2>/dev/null || echo MERGEABLE ;;
  "pr review 9 "*) [[ ! -e "$LOG_DIR/approve_fails" ]] || exit 1 ;;
  "pr merge 9 "*) [[ ! -e "$LOG_DIR/merge_fails" ]] || exit 1 ;;
  "api repos/{owner}/{repo}/pulls/9/reviews --jq "*) echo 77 ;;
  "api -X PUT repos/{owner}/{repo}/pulls/9/reviews/77/dismissals "*) [[ ! -e "$LOG_DIR/dismiss_fails" ]] || exit 1 ;;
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
[[ ! -e "$LOG_DIR/lane_done_fails" ]]
STUB
chmod +x "$repo/scripts/lane"
printf '.worktrees/\n.review-results/\n' > "$repo/.gitignore"
git -C "$repo" add .gitignore scripts
gc() { git -C "$1" -c user.name=t -c user.email=t@t commit -q "${@:2}"; }
gc "$repo" -m init
lane="$repo/.worktrees/9139-x"
git -C "$repo" worktree add -q "$lane" -b feat/9139-x
# approved: the head when the owner said yes. head: a later fix outside protected paths.
gc "$lane" --allow-empty -m approved; approved="$(git -C "$lane" rev-parse HEAD)"
mkdir -p "$lane/docs"; echo fix > "$lane/docs/x.md"; git -C "$lane" add docs/x.md
gc "$lane" -m fix; head="$(git -C "$lane" rev-parse HEAD)"
# prot: a later commit that touches a protected path (.github/).
mkdir -p "$lane/.github"; echo x > "$lane/.github/x.yml"; git -C "$lane" add .github/x.yml
gc "$lane" -m prot; prot="$(git -C "$lane" rev-parse HEAD)"
git -C "$lane" reset -q --hard "$head"
stamp="$(git -C "$lane" rev-parse --path-format=absolute --git-path verify-ok)"
mkdir -p "$lane/.review-results"
for r in intended-vs-implemented code-review security-audit security-audit-static ponytail-review; do
  printf '## Critical\nNone.\n' > "$lane/.review-results/$r.md"
done

fm() { (cd "${CWD:-$repo}" && PATH="$bin:$PATH" bash "$repo/scripts/foreman" "$@" 2>&1); }
# reset [sha]: PR head, verify stamp and recorded reviews all at sha (default: head).
reset() {
  rm -f "$log"/*; echo "${1:-$head}" > "$log/head"; echo "${1:-$head}" > "$stamp"
  fm record-reviews 9 > /dev/null || echo "fixture: record-reviews failed" >&2
  rm -f "$log/calls"
}
merge() { fm merge "$@"; }
calls() { cat "$log/calls" 2>/dev/null; }
# refused <text>: the last run failed, approved and merged nothing, and its output names <text>.
refused() {
  [[ $rc -ne 0 && "$out" == *"$1"* ]] && ! grep -qE '^(gh pr (merge|review)|lane done)' "$log/calls" 2>/dev/null &&
    echo 1 || echo 0
}

# --- AC1: approve, squash-merge pinned to the reviewed head, lane done, summary ----------------
reset
out="$(merge 9 "$approved" --po-ok)"; rc=$?
c="$(calls)"
check "AC1: foreman merge succeeds after the owner's approval and clean reviews (rc=$rc)" \
  "$([[ $rc -eq 0 ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC1: the foreman approves the PR on GitHub" "$(yes_if grep -q '^gh pr review 9 --approve' <<<"$c")"
check "AC1: the foreman squash-merges pinned to the reviewed head" \
  "$(yes_if grep -qx "gh pr merge 9 --squash --match-head-commit $head" <<<"$c")"
check "AC1: it never merges with --admin" "$(yes_if bash -c '! grep -q -- --admin <<<"$1"' _ "$c")"
line_of() { grep -nE "^$1" <<<"$c" | head -1 | cut -d: -f1; }
check "AC1: approve comes before merge, lane done after it" \
  "$(yes_if test "$(line_of 'gh pr review')" -lt "$(line_of 'gh pr merge')" -a "$(line_of 'gh pr merge')" -lt "$(line_of 'lane done')")"
check "AC1: the lane is cleaned up with scripts/lane done <issue>" "$(yes_if grep -qx 'lane done 9139' <<<"$c")"
check "AC1: the output asks for the merge summary (changed, found and fixed, not tested)" \
  "$(yes_if bash -c '[[ "$1" == *summary* && "$1" == *"not tested"* ]]' _ "$out")"

reset; touch "$log/approve_fails"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC1: a failed approval stops before the merge and says so" \
  "$(yes_if test "$rc" -ne 0 -a -z "$(grep '^gh pr merge' "$log/calls")" -a -n "$(grep -i 'approv' <<<"$out")")"

reset; touch "$log/merge_fails"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC1: a failed merge stops before lane done" \
  "$(yes_if test "$rc" -ne 0 -a -n "$(grep '^gh pr merge' "$log/calls")" -a -z "$(grep '^lane done' "$log/calls")")"
# The ruleset counts a leftover approval; a lane could then merge by a route the hook misses.
check "AC1: a failed merge dismisses the approval it just gave, and says so" \
  "$(yes_if test -n "$(grep '^gh api -X PUT repos/{owner}/{repo}/pulls/9/reviews/77/dismissals' "$log/calls")" \
    -a -n "$(grep -i 'dismissed' <<<"$out")")"
reset; touch "$log/merge_fails" "$log/dismiss_fails"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC1: a failed dismissal tells the foreman to have the owner dismiss it in GitHub" \
  "$(yes_if test "$rc" -ne 0 -a -n "$(grep 'could NOT be dismissed' <<<"$out")")"
reset; touch "$log/lane_done_fails"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC1: a failed lane done after the merge fails and names lane done" \
  "$(yes_if test "$rc" -ne 0 -a -n "$(grep '^gh pr merge' "$log/calls")" -a -n "$(grep 'lane done' <<<"$out")")"

# --- AC3: hard stops: no approval, no merge, and the owner is told why ------------------------
reset
out="$(merge 9 "$approved")"; rc=$?
check "AC3: without the owner's approval (--po-ok) the foreman doesn't merge; lane text is never approval" "$(refused 'Lane #')"
reset
out="$(merge 9 "$approved" --po-ok --admin)"; rc=$?
check "AC3: extra arguments are refused" "$(refused usage)"

reset; rm -f "$stamp"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: verify not run at the head: no merge, the refusal names verify" "$(refused verify)"
reset; echo "$approved" > "$stamp"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: verify green only at an older commit: no merge" "$(refused verify)"

reset; echo CONFLICTING > "$log/mergeable"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: a conflicting PR is not merged and the refusal says conflict" "$(refused conflict)"
reset; echo UNKNOWN > "$log/mergeable"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: unknown mergeability is not merged" "$(refused mergeab)"
reset; echo true > "$log/draft"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: a draft PR is not merged" "$(refused draft)"

reset; echo "$prot" > "$log/head"; echo "$prot" > "$stamp"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: head moved after the reviews: no approval, no merge" "$(refused 'head moved')"

reset; rm -f "$lane/.review-results/security-audit.md"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: a missing review result: no merge, the refusal names it" "$(refused security-audit)"
printf '## Critical\nNone.\n' > "$lane/.review-results/security-audit.md"
reset; echo LGTM > "$lane/.review-results/code-review.md"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: a result without a Critical heading: no merge" "$(refused code-review)"
printf '## Critical\nNone.\n' > "$lane/.review-results/code-review.md"
reset; echo '## Critical: edited later' > "$lane/.review-results/ponytail-review.md"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: a result changed after the reviews were recorded: no merge" "$(refused review)"
printf '## Critical\nNone.\n' > "$lane/.review-results/ponytail-review.md"

# PO decision A (2026-12-29): a commit after the owner's yes that touches a protected path needs a new yes.
reset "$prot"
out="$(merge 9 "$approved" --po-ok)"; rc=$?
check "PO A: a post-approval commit touching .github/ is not merged; the foreman is told to ask the owner" \
  "$(yes_if test "$(refused 'ask the owner')" -eq 1 -a -n "$(grep -F '.github/x.yml' <<<"$out")")"
reset "$prot"
out="$(merge 9 "$prot" --po-ok)"; rc=$?
check "PO A: after the owner's new yes at that head, the merge goes through" "$(yes_if test "$rc" -eq 0)"

reset
out="$(FOREMAN_AGENT=copilot merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: the Copilot foreman's merge refuses and points to the owner's one click in GitHub" "$(refused GitHub)"
reset
out="$(CWD="$lane" merge 9 "$approved" --po-ok)"; rc=$?
check "AC3: foreman merge run from a lane worktree refuses" "$(refused 'main checkout')"
reset
out="$(merge 9 'aaa;x' --po-ok)"; rc=$?
check "AC3: a malformed approved sha is refused" "$(refused sha)"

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
gc "$vrepo" -m init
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

# --- AC2: only the Claude foreman merges, and only through scripts/foreman merge ---------------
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
  'gh api graphql -F query=@m.graphql' 'gh api graphql --input m.json' \
  'gh alias set m "pr merge"' 'scripts/foreman merge 9 aaa111 --po-ok' $'gh pr \\\nmerge 9' \
  "git -c alias.m='!gh pr merge 9' m" "git config alias.m '!gh pr merge 9'" \
  'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.m GIT_CONFIG_VALUE_0=x git m' \
  'bash scripts/foreman merge 9 aaa111 --po-ok'; do
  check "AC2: a lane running '$cmd' is denied" "$(denied "$lane" "$cmd")"
done
check "AC2: the lane denial says only the Claude foreman merges" "$(yes_if grep -q 'Claude foreman' "$log/hook.err")"
for cmd in 'gh pr view 9' 'git status' 'gh pr create --draft --title x --body y' 'echo merge' \
  'gh pr view $(git branch --show-current)' 'git config user.name x' 'git -c alias.st=status st'; do
  check "AC2: a lane running '$cmd' is allowed" "$(allowed "$lane" "$cmd")"
done
check "AC2: the Copilot foreman (FOREMAN_AGENT=copilot) running gh pr merge is denied" \
  "$(FOREMAN_AGENT=copilot denied "$repo" 'gh pr merge 9 --squash --match-head-commit aaa111')"
check "AC2: the Copilot foreman running scripts/foreman merge is denied" \
  "$(FOREMAN_AGENT=copilot denied "$repo" 'scripts/foreman merge 9 aaa111 --po-ok')"
guard_denies() {
  jq -nc --arg c "$1" '{"toolName":"bash","toolArgs":({"command":$c}|tojson)}' | bash "$GUARD" > /dev/null 2>&1
  [[ $? -eq 2 ]] && echo 1 || echo 0
}
check "AC2: a Copilot payload is denied gh pr merge by the Copilot guard" "$(guard_denies 'gh pr merge 9')"
check "AC2: the Copilot guard denies scripts/foreman merge (shared scan)" "$(guard_denies 'scripts/foreman merge 9 aaa111 --po-ok')"
check "AC2: the Copilot guard denies a backslash-newline gh pr merge (shared scan)" "$(guard_denies $'gh pr \\\nmerge 9')"
check "AC2: the Copilot guard still allows the merge card" \
  "$(jq -nc --arg c 'bash scripts/foreman merge-card 9' '{"toolName":"bash","toolArgs":({"command":$c}|tojson)}' |
     bash "$GUARD" > /dev/null 2>&1 && echo 1 || echo 0)"
check "AC2: the Claude foreman running scripts/foreman merge is allowed" "$(allowed "$repo" 'scripts/foreman merge 9 aaa111 --po-ok')"
check "AC2: the Claude foreman's direct gh pr merge is denied (it would skip the hard stops)" \
  "$(denied "$repo" 'gh pr merge 9 --squash --match-head-commit aaa111')"
check "AC2: the denial points the foreman to scripts/foreman merge" "$(yes_if grep -q 'scripts/foreman merge' "$log/hook.err")"
check "AC2: the Claude foreman's gh pr merge --admin=true is denied" \
  "$(denied "$repo" 'gh pr merge 9 --squash --admin=true --match-head-commit aaa111')"
check "AC2: the Claude foreman's gh api merge route is denied" "$(denied "$repo" 'gh api -X PUT repos/o/r/pulls/9/merge')"
check "AC2: outside a git repo the hook denies (role unknown)" "$(denied "$tmp" 'gh pr view 9')"
s="$ROOT/.claude/settings.json"
check "AC2: settings.json no longer denies gh pr merge for every role" \
  "$(yes_if bash -c '! jq -e ".permissions.deny[] | select(startswith(\"Bash(gh pr merge\"))" "$1" > /dev/null' _ "$s")"
check "AC2: the role gate is a PreToolUse Bash hook in settings.json" \
  "$(yes_if bash -c 'jq -e ".hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command | select(contains(\"/.claude/hooks/merge-role-gate.sh\"))" "$1" > /dev/null' _ "$s")"
for f in .claude/hooks/merge-role-gate.sh .claude/hooks/lib/gh-git-scan.sh scripts/foreman; do
  check "AC2: $f is synced (SYNC_FILES)" "$(yes_if grep -qxF "  $f" "$ROOT/scripts/sync-workflow.sh")"
done
check "AC2: the gate and its scan lib live only in .claude/hooks/, which agents can't write" \
  "$(yes_if test -f "$ROOT/.claude/hooks/merge-role-gate.sh" -a -f "$ROOT/.claude/hooks/lib/gh-git-scan.sh" \
     -a ! -e "$ROOT/scripts/hooks/merge-role-gate.sh" -a ! -e "$ROOT/scripts/hooks/lib/gh-git-scan.sh")"

# --- AC4: docs ---------------------------------------------------------------------------------
f="$ROOT/docs/agents/foreman.md"; a="$ROOT/AGENTS.md"
for d in "$f" "$a"; do
  n="${d#"$ROOT"/}"
  check "AC4: $n says the foreman merges after the owner's checkpoint approval" \
    "$(yes_if grep -qiE "foreman merges after the owner's checkpoint approval" "$d")"
  check "AC4: $n says releases still need the owner" "$(yes_if grep -qiE 'releases still need the owner' "$d")"
  check "AC4: $n no longer says the owner merges" "$(yes_if bash -c '! grep -qiE "the owner merges|foreman never merges" "$1"' _ "$d")"
done
for stop in 'verify' 'conflict' 'head moved' 'Lane #' 'draft'; do
  check "AC4: foreman.md lists the hard stop: $stop" "$(yes_if bash -c 'grep -i "hard stop" -A10 "$1" | grep -qiF -- "$2"' _ "$f" "$stop")"
done
check "PO A: foreman.md says a post-approval commit on a protected path needs a new yes" \
  "$(yes_if grep -qiE 'protected path.*ask|ask.*protected path' "$f")"
check "PO B: foreman.md records --po-ok as a known limit" "$(yes_if grep -qiE 'known limit.*--po-ok|--po-ok.*known limit' "$f")"
check "AC4: setup-decisions.md records the decision (#139)" \
  "$(yes_if grep -qF '#139' "$ROOT/docs/agents/setup-decisions.md")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
