#!/usr/bin/env bash
# Tests for #152: Copilot foreman (start, review, merge card, attribution config, Claude path
# unchanged, guard hardening). Run directly: bash tests/scripts/copilot-foreman.test.sh
# Everything runs in a throwaway repo with stub claude/copilot/gh; nothing real is started.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GUARD="$ROOT/scripts/hooks/copilot-git-guard.sh"
REVIEWERS=(intended-vs-implemented code-review security-audit security-audit-static ponytail-review)

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }

unset GIT_DIR GIT_WORK_TREE FOREMAN_AGENT FOREMAN_MODEL
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd -P "$tmp" && pwd)"

# --- fixture: main checkout + one lane worktree, stubs log what they were called with -------
bin="$tmp/bin"; log="$tmp/log"; mkdir -p "$bin" "$log"
cat > "$bin/claude" <<'STUB'
#!/usr/bin/env bash
{ echo "cwd=$PWD"; echo "argc=$#"; echo "args=$*"; echo "agent=${FOREMAN_AGENT:-}"; } > "$LOG_DIR/claude"
STUB
# Each copilot call gets its own log file (reviewers run in parallel); stdout is its "review".
cat > "$bin/copilot" <<'STUB'
#!/usr/bin/env bash
f="$(mktemp "$LOG_DIR/copilot.XXXXXX")"
{ echo "cwd=$PWD"; echo "agent=${FOREMAN_AGENT:-}"; echo "model_env=${FOREMAN_MODEL:-}"
  [[ -f bundle.md ]] && echo "bundle=yes"; printf 'arg=%s\n' "$@"; } > "$f"
echo "review findings from copilot"
echo "copilot stderr noise" >&2
STUB
# PR view prints "<head branch> <head sha> <cross-repo>"; $LOG_DIR/head moves the head.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
head="$(cat "$LOG_DIR/head" 2>/dev/null || echo aaa111)"
case "$*" in
  "pr view 9 "*) echo "feat/9152-x $head false" ;;
  "pr view 8 "*) echo "feat/no-worktree $head false" ;;
  "pr view 7 "*) echo "feat/9152-x $head true" ;;
  *) echo "gh stub: unexpected: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$bin/claude" "$bin/copilot" "$bin/gh"
export LOG_DIR="$log"

repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
mkdir -p "$repo/scripts"
cp "$ROOT/scripts/foreman" "$repo/scripts/" 2>/dev/null
cp -R "$ROOT/scripts/foreman-reviewers" "$repo/scripts/" 2>/dev/null
# Stub review bundle: the real one calls gh several times.
cat > "$repo/scripts/review-bundle" <<'STUB'
#!/usr/bin/env bash
d="$(mktemp -d)"; printf 'bundle for PR %s\n' "$1" > "$d/pr-$1.md"; echo "$d/pr-$1.md"
STUB
printf '.worktrees/\n.review-results/\n' > "$repo/.gitignore"
git -C "$repo" add .gitignore scripts >/dev/null 2>&1
git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m init
lane="$repo/.worktrees/9152-x"
git -C "$repo" worktree add -q "$lane" -b feat/9152-x
run() { (cd "$1" && shift && PATH="$bin:$PATH" bash "$repo/scripts/foreman" "$@" 2>&1); }
copilot_logs() { cat "$log"/copilot.* 2>/dev/null; }

# --- AC1: Copilot foreman starts in the main checkout on gpt-6.3-astra; --model overrides ------
run "$lane" start --agent copilot > /dev/null
c="$(copilot_logs)"
check "AC1: start --agent copilot runs copilot" "$(yes_if test -n "$c")"
check "AC1: Copilot foreman starts in the main checkout (even when run from a lane)" \
  "$(yes_if grep -qxF "cwd=$repo" <<<"$c")"
check "AC1: default model is gpt-6.3-astra" "$(yes_if grep -qx 'arg=gpt-6.3-astra' <<<"$c")"
check "AC1: the Copilot foreman knows it is Copilot (FOREMAN_AGENT=copilot)" "$(yes_if grep -qx 'agent=copilot' <<<"$c")"
check "AC1: no GitHub MCP tools in the foreman session (--disable-builtin-mcps)" \
  "$(yes_if grep -qx 'arg=--disable-builtin-mcps' <<<"$c")"
rm -f "$log"/copilot.*
run "$repo" start --agent copilot --model gpt-x.1 > /dev/null
c="$(copilot_logs)"
check "AC1: --model X picks another model" "$(yes_if grep -qx 'arg=gpt-x.1' <<<"$c")"
check "AC1: the picked model is exported for handover (FOREMAN_MODEL)" "$(yes_if grep -qx 'model_env=gpt-x.1' <<<"$c")"
rm -f "$log"/copilot.*
out="$(run "$repo" start --agent copilot --model 'x;touch pwned')"; rc=$?
check "AC1: a malformed --model is refused" "$(yes_if test "$rc" -ne 0 -a ! -e "$repo/pwned" -a -z "$(copilot_logs)")"
out="$(run "$repo" start --agent gemini)"; rc=$?
check "AC1: an unknown --agent is refused" "$(yes_if test "$rc" -ne 0)"

# --- AC2: no flag means Claude, exactly as typing `claude` -----------------------------------
run "$lane" start > /dev/null
c="$(cat "$log/claude" 2>/dev/null)"
check "AC2: start with no flag runs claude in the main checkout" "$(yes_if grep -qxF "cwd=$repo" <<<"$c")"
check "AC2: start with no flag passes claude no arguments (same as typing claude)" "$(yes_if grep -qx 'argc=0' <<<"$c")"
check "AC2: start with no flag sets no FOREMAN_AGENT" "$(yes_if grep -qx 'agent=' <<<"$c")"
rm -f "$log/claude"
out="$(run "$repo" start --model x)"; rc=$?
check "AC2: --model without --agent copilot is refused (claude stays plain)" \
  "$(yes_if test "$rc" -ne 0 -a ! -e "$log/claude")"
# The Claude setup files are pinned. Change them only on purpose, and update the pins with it.
pins="$(cat <<'PINS'
5d25a7ee3e2b0d47f16e2ef8ea7a68051c87c6e2 .claude/hooks/fixed-proof-gate.sh
ff4d4f5c4073ac909cd140db7d48791606e3b4c3 .claude/hooks/foreman-no-code-gate.sh
17f22a8507b90b15c40373162773e2c044ef2eee .claude/hooks/foreman-no-read-src-gate.sh
792f122bf716cb9a9de48bbe156f62d313b8b968 .claude/hooks/idea-detection-nudge.sh
6ceef6b46bd94f990b7da31cbd08bc805c10551e .claude/hooks/lib/tool-paths.sh
3bbb66d16e5f3007a4bd0a079f94e1a581bc0e8d .claude/hooks/no-session-rename.sh
f47ccd525d4f2ba15fd67c0026eac8987d0b989f .claude/hooks/on-stop-nudge.sh
976fa9014aaca7758ae63011606ac0798bc1cde1 .claude/hooks/post-write-check.sh
5f861bef342fd2e1cb091ed0cde9ff0ccf2c4518 .claude/hooks/review-dispatch-nudge.sh
252f7bcc54f967677f8ba771e510813d3f913d89 .claude/hooks/strip-attribution.sh
5bea6fdd2c2be643ee38331d42ac4345d04065ef .claude/hooks/sync-workflow-on-start.sh
05a233b7df4fc65f4d1ee552c315d7789895425c .claude/hooks/ui-taste-gate.sh
52758cb034b0d77a98862e239b943ad72d83e691 .claude/settings.json
ed91bd9d98596e09df1e164b51f7582254db2126 docs/agents/foreman.md
PINS
)"
now="$(cd "$ROOT" && git ls-files .claude/settings.json .claude/hooks docs/agents/foreman.md | LC_ALL=C sort |
  while IFS= read -r f; do printf '%s %s\n' "$(git hash-object "$f")" "$f"; done)"
check "AC2: .claude/settings.json, .claude/hooks/ and docs/agents/foreman.md are unchanged" \
  "$(yes_if test "$now" == "$pins")"

# --- AC3: review runs 5 reviewers as copilot -p, results in the lane worktree ----------------
rm -f "$log"/copilot.*
mkdir -p "$lane/.review-results"; echo stale > "$lane/.review-results/code-review.md"
out="$(run "$repo" review 9)"; rc=$?
c="$(copilot_logs)"
check "AC3: review 9 succeeds (rc=$rc)" "$(yes_if test "$rc" -eq 0)"
check "AC3: review runs 5 copilot calls" "$(yes_if test "$(ls "$log"/copilot.* 2>/dev/null | wc -l | tr -d ' ')" -eq 5)"
check "AC3: every reviewer runs non-interactive (-p)" "$(yes_if test "$(grep -cx 'arg=-p' <<<"$c")" -eq 5)"
# The lane can commit .github/hooks or AGENTS.md; Copilot loads those from its cwd.
check "AC3: reviewers run outside the repo, in a dir holding only the bundle" \
  "$(yes_if bash -c '[[ $(grep -c "^cwd=" <<<"$1") -eq 5 && $(grep -c "^cwd=$2" <<<"$1") -eq 0 && $(grep -cx bundle=yes <<<"$1") -eq 5 ]]' _ "$c" "$repo")"
check "AC3: reviewers load no custom instructions" "$(yes_if test "$(grep -cx 'arg=--no-custom-instructions' <<<"$c")" -eq 5)"
check "AC3: copilot stderr stays out of the result" \
  "$(yes_if bash -c '! grep -q "stderr noise" "$1"/.review-results/*.md' _ "$lane")"
check "AC3: reviewers get read-only tools (no shell, no write)" \
  "$(yes_if test "$(grep -cx 'arg=--available-tools=view,rg,glob' <<<"$c")" -eq 5)"
for r in "${REVIEWERS[@]}"; do
  check "AC3: .review-results/$r.md written in the lane worktree" \
    "$(yes_if grep -q 'review findings from copilot' "$lane/.review-results/$r.md")"
done
out="$(run "$repo" review 8)"; rc=$?
check "AC3: review of a PR with no lane worktree refuses" "$(yes_if test "$rc" -ne 0)"
out="$(run "$repo" review '9;x')"; rc=$?
check "AC3: review refuses a non-numeric PR" "$(yes_if test "$rc" -ne 0)"
out="$(run "$repo" review 7)"; rc=$?
check "AC3: review refuses a cross-repo PR that shares the lane's branch name" "$(yes_if test "$rc" -ne 0)"

# --- AC4: merge card refuses until all 5 results exist ---------------------------------------
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: with all 5 results merge-card prints the merge command" \
  "$(yes_if bash -c '[[ $2 -eq 0 && "$1" == *"gh pr merge 9 --squash"* ]]' _ "$out" "$rc")"
rm -f "$lane/.review-results/security-audit.md" "$lane/.review-results/ponytail-review.md"
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: merge-card with 3 of 5 results refuses" "$(yes_if test "$rc" -ne 0)"
check "AC4: refusal names the missing results" \
  "$(yes_if bash -c '[[ "$1" == *security-audit* && "$1" == *ponytail-review* && "$1" != *code-review* ]]' _ "$out")"
check "AC4: refusal prints no merge command" "$(yes_if bash -c '[[ "$1" != *"gh pr merge"* ]]' _ "$out")"
: > "$lane/.review-results/security-audit.md"; echo ok > "$lane/.review-results/ponytail-review.md"
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: an empty result counts as missing" "$(yes_if test "$rc" -ne 0)"
# The lane can write its own .review-results/; only what review wrote counts.
run "$repo" review 9 > /dev/null
echo "LGTM" > "$lane/.review-results/code-review.md"
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: a result changed after review is refused" "$(yes_if bash -c '[[ $2 -ne 0 && "$1" != *"gh pr merge"* ]]' _ "$out" "$rc")"
run "$repo" review 9 > /dev/null
echo bbb222 > "$log/head"
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: results from before the latest push are refused" "$(yes_if bash -c '[[ $2 -ne 0 && "$1" != *"gh pr merge"* ]]' _ "$out" "$rc")"
rm -f "$log/head"

# --- AC6: no Co-authored-by from Copilot -----------------------------------------------------
check "AC6: repo-level Copilot config sets includeCoAuthoredBy false" \
  "$(yes_if bash -c 'jq -e ".includeCoAuthoredBy == false" "$1" > /dev/null' _ "$ROOT/.github/copilot/settings.json")"

# --- guard hardening (PO comment 2026-12-26) -------------------------------------------------
payload() { jq -nc --arg t "$1" --argjson a "$2" '{"timestamp":1,"cwd":"/tmp","toolName":$t,"toolArgs":($a|tojson)}'; }
sh_args() { jq -nc --arg c "$1" '{"command":$c}'; }
denies() {
  local out rc
  out="$(bash "$GUARD" <<<"$1" 2>/dev/null)"; rc=$?
  [[ $rc -eq 2 && "$(jq -r '.permissionDecision // empty' <<<"$out" 2>/dev/null)" == deny ]] && echo 1 || echo 0
}
allows() { bash "$GUARD" <<<"$1" >/dev/null 2>&1 && echo 1 || echo 0; }

for cmd in 'GIT push --force' 'Gh pr merge 1' 'gh PR MERGE 1' 'git push --mirr' 'git push origin --dele x' \
  'git push --forc origin x' 'git -calias.p=push p --force' 'git --config-env=alias.p=X p' \
  'git config alias.p push' 'git config --global alias.p "push --force"' 'gh alias set m "pr merge"' \
  'gh alias import a.yml' "sed -i '' s/x/y/ scripts/hooks/copilot-git-guard.sh" 'echo x > .git/config' \
  'rm -rf scripts/hooks' 'ln -s scripts/hooks h' 'cat x > scripts//hooks/copilot-git-guard.sh' \
  'cp x scripts/./hooks/copilot-git-guard.sh' 'cd .git;echo x>config' 'git push origin :feat/x' \
  'git config include.path /tmp/evil' 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.p GIT_CONFIG_VALUE_0=push git p'; do
  check "guard: '$cmd' is denied" "$(denies "$(payload bash "$(sh_args "$cmd")")")"
done
check "guard: an input field is scanned like command" \
  "$(denies "$(payload bash '{"command":"echo ok","input":"gh pr merge 1"}')")"
check "guard: a tool not on the allowlist (write_bash) is denied" \
  "$(denies "$(payload write_bash '{"input":"ls"}')")"
check "guard: editing scripts/hooks/** is denied" \
  "$(denies "$(payload edit '{"path":"scripts/hooks/copilot-git-guard.sh","old_str":"a","new_str":"b"}')")"
check "guard: creating in .github/hooks/** is denied" \
  "$(denies "$(payload create '{"path":".github/hooks/copilot.json","file_text":"{}"}')")"
check "guard: editing .git/** by absolute path is denied" \
  "$(denies "$(payload edit '{"path":"/x/repo/.git/config","old_str":"a","new_str":"b"}')")"
check "guard: an apply_patch touching scripts/hooks/** is denied" \
  "$(denies "$(payload apply_patch '{"input":"*** Begin Patch\n*** Update File: scripts/hooks/copilot-git-guard.sh\n@@\n-a\n+b\n*** End Patch"}')")"
check "guard: editing .github/copilot/settings.json is denied" \
  "$(denies "$(payload edit '{"path":".github/copilot/settings.json","old_str":"a","new_str":"b"}')")"
check "guard: an edit of docs/x.md is allowed" \
  "$(allows "$(payload edit '{"path":"docs/x.md","old_str":"a","new_str":"b"}')")"
check "guard: viewing scripts/hooks/** is allowed" \
  "$(allows "$(payload view '{"path":"scripts/hooks/copilot-git-guard.sh"}')")"
check "guard: an edit of .gitignore is allowed" \
  "$(allows "$(payload edit '{"path":".gitignore","old_str":"a","new_str":"b"}')")"
for cmd in 'git status' 'git push --force-with-lease origin feat/1-x' 'gh pr view 1' 'bash scripts/foreman merge-card 9' \
  'git push --follow-tags origin feat/1-x' 'git push --dry-run origin feat/1-x'; do
  check "guard: '$cmd' is allowed" "$(allows "$(payload bash "$(sh_args "$cmd")")")"
done
check "guard: Claude's payload (tool_name Bash) is not held to the Copilot tool allowlist" \
  "$(allows "$(jq -nc '{"tool_name":"Bash","tool_input":{"command":"git status"}}')")"
check "guard: scripts/copilot-smoke.sh is removed" "$(yes_if test ! -e "$ROOT/scripts/copilot-smoke.sh")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
