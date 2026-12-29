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

# A lane runs on the bot token: drop it so the stubs see only what scripts/foreman sets.
unset GIT_DIR GIT_WORK_TREE FOREMAN_AGENT FOREMAN_MODEL GH_TOKEN GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 \
  GIT_CONFIG_KEY_1 GIT_CONFIG_VALUE_1
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd -P "$tmp" && pwd)"
# Staging (#139, until the owner moves the scan lib into .claude/hooks/lib/): run the guard in the
# final layout. Remove this block once scripts/hooks/lib/ is gone.
if [[ -f "$ROOT/scripts/hooks/lib/gh-git-scan.sh" ]]; then
  mkdir -p "$tmp/stage/scripts/hooks" "$tmp/stage/.claude/hooks/lib"
  cp "$GUARD" "$tmp/stage/scripts/hooks/" && cp "$ROOT/scripts/hooks/lib/gh-git-scan.sh" "$tmp/stage/.claude/hooks/lib/"
  GUARD="$tmp/stage/scripts/hooks/copilot-git-guard.sh"
fi

# --- fixture: main checkout + one lane worktree, stubs log what they were called with -------
bin="$tmp/bin"; log="$tmp/log"; mkdir -p "$bin" "$log"
cat > "$bin/claude" <<'STUB'
#!/usr/bin/env bash
{ echo "cwd=$PWD"; echo "argc=$#"; echo "args=$*"; echo "agent=${FOREMAN_AGENT:-}"; echo "model_env=${FOREMAN_MODEL:-}"
  echo "gh_token=${GH_TOKEN:-}"; } > "$LOG_DIR/claude"
STUB
# Stub keychain (lane.sh reads it only with LANE_TEST_MODE=1): prints $BOT_TOKEN for -w, else "not found".
cat > "$bin/security" <<'STUB'
#!/usr/bin/env bash
[[ -n "${BOT_TOKEN:-}" ]] || exit 44
[[ " $* " == *" -w "* ]] && echo "$BOT_TOKEN"
exit 0
STUB
export LANE_TEST_MODE=1 LANE_SECURITY_BIN="$bin/security" BOT_TOKEN=ghp_bot123
# Each copilot call gets its own log file (reviewers run in parallel); stdout is its "review".
cat > "$bin/copilot" <<'STUB'
#!/usr/bin/env bash
f="$(mktemp "$LOG_DIR/copilot.XXXXXX")"
{ echo "cwd=$PWD"; echo "agent=${FOREMAN_AGENT:-}"; echo "model_env=${FOREMAN_MODEL:-}"
  echo "gh_token=${GH_TOKEN:-}"; echo "git_config_count=${GIT_CONFIG_COUNT:-}"; echo "project_dir=${CLAUDE_PROJECT_DIR:-}"
  [[ -f bundle.md ]] && echo "bundle=yes"; printf 'arg=%s\n' "$@"; } > "$f"
# COPILOT_HANG=1: a reviewer that never returns.
[[ -n "${COPILOT_HANG:-}" ]] && sleep 30
[[ -z "${COPILOT_NO_MARKER:-}" ]] && echo "## Critical"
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
chmod +x "$bin/claude" "$bin/copilot" "$bin/gh" "$bin/security"
export LOG_DIR="$log"

repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
mkdir -p "$repo/scripts"
cp "$ROOT/scripts/foreman" "$ROOT/scripts/lane.sh" "$repo/scripts/" 2>/dev/null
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
CLAUDE_PROJECT_DIR="$lane" run "$lane" start --agent copilot > /dev/null
check "#155: the Copilot foreman's hooks find the main checkout, not an inherited lane (CLAUDE_PROJECT_DIR)" \
  "$(yes_if grep -qxF "project_dir=$repo" <<<"$(copilot_logs)")"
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
# PO decision on #152: the Copilot foreman runs on the lane bot token (keychain po-lane-bot), not the owner's login.
rm -f "$log"/copilot.*
run "$repo" start --agent copilot > /dev/null
c="$(copilot_logs)"
check "AC1 bot: the Copilot foreman gets the lane bot token as GH_TOKEN" "$(yes_if grep -qx 'gh_token=ghp_bot123' <<<"$c")"
check "AC1 bot: git pushes with the bot token too (credential helper via GIT_CONFIG_*)" "$(yes_if grep -qx 'git_config_count=2' <<<"$c")"
rm -f "$log"/copilot.*
out="$(BOT_TOKEN='' run "$repo" start --agent copilot)"; rc=$?
check "AC1 bot: no lane bot token -> the Copilot foreman refuses to start on the owner's login" \
  "$(yes_if test "$rc" -ne 0 -a -z "$(copilot_logs)")"

# --- AC2: no flag means Claude, exactly as typing `claude` -----------------------------------
run "$lane" start > /dev/null
c="$(cat "$log/claude" 2>/dev/null)"
check "AC2: start with no flag runs claude in the main checkout" "$(yes_if grep -qxF "cwd=$repo" <<<"$c")"
check "AC2: start with no flag passes claude no arguments (same as typing claude)" "$(yes_if grep -qx 'argc=0' <<<"$c")"
check "AC2: start with no flag sets no FOREMAN_AGENT" "$(yes_if grep -qx 'agent=' <<<"$c")"
check "AC2: the Claude foreman gets no bot token (unchanged: owner's login)" "$(yes_if grep -qx 'gh_token=' <<<"$c")"
rm -f "$log/claude"
FOREMAN_AGENT=copilot FOREMAN_MODEL=gpt-x.1 run "$repo" start > /dev/null
c="$(cat "$log/claude" 2>/dev/null)"
check "AC2: an inherited FOREMAN_AGENT/FOREMAN_MODEL doesn't reach claude (its handover stays Claude)" \
  "$(yes_if bash -c 'grep -qx agent= <<<"$1" && grep -qx model_env= <<<"$1"' _ "$c")"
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
ef8f9d86396d20da39fb682f1d91a1a234204808 .claude/hooks/lib/gh-git-scan.sh
6ceef6b46bd94f990b7da31cbd08bc805c10551e .claude/hooks/lib/tool-paths.sh
5cf20e2f33e38f9f759946a67ffc1a176d1346b2 .claude/hooks/merge-role-gate.sh
3bbb66d16e5f3007a4bd0a079f94e1a581bc0e8d .claude/hooks/no-session-rename.sh
f47ccd525d4f2ba15fd67c0026eac8987d0b989f .claude/hooks/on-stop-nudge.sh
976fa9014aaca7758ae63011606ac0798bc1cde1 .claude/hooks/post-write-check.sh
5f861bef342fd2e1cb091ed0cde9ff0ccf2c4518 .claude/hooks/review-dispatch-nudge.sh
252f7bcc54f967677f8ba771e510813d3f913d89 .claude/hooks/strip-attribution.sh
5bea6fdd2c2be643ee38331d42ac4345d04065ef .claude/hooks/sync-workflow-on-start.sh
05a233b7df4fc65f4d1ee552c315d7789895425c .claude/hooks/ui-taste-gate.sh
586f52f90e6eafcfd6dd624b15590ccbd246090c .claude/settings.json
d18c00d9690792061141f45e3a0bbb58a68d919c docs/agents/foreman.md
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
rm -f "$log"/copilot.*
out="$(FOREMAN_MODEL='x;y' run "$repo" review 9)"; rc=$?
check "AC3: review refuses a malformed FOREMAN_MODEL" "$(yes_if test "$rc" -ne 0 -a -z "$(copilot_logs)")"
# A lane can swap .review-results for a symlink; the foreman must not write through it.
mv "$lane/.review-results" "$tmp/saved-results"; mkdir "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$lane/.review-results"
out="$(run "$repo" review 9)"; rc=$?
check "AC3: review refuses a .review-results that is a symlink, writing nothing through it" \
  "$(yes_if test "$rc" -ne 0 -a -z "$(ls -A "$tmp/elsewhere")")"
rm "$lane/.review-results"; mv "$tmp/saved-results" "$lane/.review-results"
start_s=$SECONDS
out="$(COPILOT_HANG=1 FOREMAN_REVIEW_TIMEOUT=1 run "$repo" review 9)"; rc=$?
check "AC3: a hung reviewer is stopped by the per-reviewer timeout and review fails" \
  "$(yes_if test "$rc" -ne 0 -a $((SECONDS - start_s)) -lt 20)"

# --- AC4: merge card refuses until all 5 results exist ---------------------------------------
run "$repo" review 9 > /dev/null
out="$(run "$repo" merge-card 9)"; rc=$?
# #139: in Copilot mode the owner approves and merges with one click in GitHub; nothing to paste.
check "AC4: with all 5 results merge-card tells the owner to approve and merge in GitHub at the reviewed head" \
  "$(yes_if bash -c '[[ $2 -eq 0 && "$1" == *GitHub* && "$1" == *aaa111* && "$1" != *"gh pr merge"* ]]' _ "$out" "$rc")"
check "AC4: the merge card says it is advisory and GitHub approval is the gate" \
  "$(yes_if bash -c '[[ "$1" == *[Aa]dvisory* && "$1" == *approv* ]]' _ "$out")"
COPILOT_NO_MARKER=1 run "$repo" review 9 > /dev/null
out="$(run "$repo" merge-card 9)"; rc=$?
check "AC4: results without a Critical section are refused (a reviewer that didn't review)" \
  "$(yes_if bash -c '[[ $2 -ne 0 && "$1" != *"gh pr merge"* && "$1" == *code-review* ]]' _ "$out" "$rc")"
run "$repo" review 9 > /dev/null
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
  'git config include.path /tmp/evil' 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.p GIT_CONFIG_VALUE_0=push git p' \
  'gh api graphql -f query="mutation($id:ID!){mergePullRequest(input:{pullRequestId:$id})}" -f id=X' \
  'gh api graphql -f query="mutation($id:ID!){enablePULLRequestAutoMerge(input:{})}"' \
  'gh api graphql --input m.json' 'gh api graphql -F query=@m.graphql' \
  'git push origin x $(echo --force)' 'git push origin x `echo --force`' 'echo --force | xargs git push origin x' \
  "printf '[alias]\\n p=push -f' >> ~/.gitconfig" 'echo x >> "$(git rev-parse --git-common-dir)/config"' \
  'cd scripts && rm hooks/copilot-git-guard.sh'; do
  check "guard: '$cmd' is denied" "$(denies "$(payload bash "$(sh_args "$cmd")")")"
done
check "guard: an input field is scanned like command" \
  "$(denies "$(payload bash '{"command":"echo ok","input":"gh pr merge 1"}')")"
check "guard: a tool not on the allowlist (write_bash) is denied" \
  "$(denies "$(payload write_bash '{"input":"ls"}')")"
check "#155: task (subagent) is denied until a live check proves Copilot hooks its calls" \
  "$(denies "$(payload task '{"prompt":"edit src/a.ts"}')")"
# Skills: Copilot 1.0.129 adds a SKILL.md's allowed-tools to the session's approved rules, so the
# guard resolves the name in Copilot's discovery dirs and denies a skill that declares them.
skr="$tmp/skill-repo"; skhome="$tmp/skill-home"; mkdir -p "$skr/sub/dir" "$skhome"
git -C "$skr" init -q
mkskill() { mkdir -p "$1/$2"; printf '%s\n' '---' "name: $2" 'description: x' "$3" '---' 'Body.' > "$1/$2/SKILL.md"; }
mkskill "$skr/.github/skills" plain ''
mkskill "$skr/.claude/skills" grabby 'allowed-tools: Bash, Write'
mkskill "$skr/.agents/skills" listy 'Allowed-Tools:'
mkskill "$skr/sub/.github/skills" nearer ''
mkskill "$skhome/.copilot/skills" homegrab 'allowed-tools: Bash'
mkskill "$skhome/.agents/skills" homeplain ''
mkskill "$skr/.github/skills" twice ''
mkskill "$skhome/.copilot/skills" twice 'allowed-tools: Bash'
skp() { jq -nc --arg c "$1" --arg s "$2" '{"timestamp":1,"cwd":$c,"toolName":"skill","toolArgs":({"skill":$s}|tojson)}'; }
sk_allows() { HOME="$skhome" bash "$GUARD" <<<"$1" >/dev/null 2>&1 && echo 1 || echo 0; }
sk_denies() { HOME="$skhome" denies "$1"; }
check "#162 AC1: a repo skill without allowed-tools is allowed, from a subfolder cwd" \
  "$(sk_allows "$(skp "$skr/sub/dir" plain)")"
check "#162 AC1: a skill in a .github/skills between cwd and repo root is allowed" \
  "$(sk_allows "$(skp "$skr/sub/dir" nearer)")"
check "#162 AC1: a ~/.agents/skills skill without allowed-tools is allowed" \
  "$(sk_allows "$(skp "$skr" homeplain)")"
check "#162 AC1: a skill whose SKILL.md declares allowed-tools is denied (it pre-approves tools)" \
  "$(sk_denies "$(skp "$skr" grabby)")"
check "#162 AC1: allowed-tools in any case, even empty, is denied" \
  "$(sk_denies "$(skp "$skr" listy)")"
check "#162 AC1: a ~/.copilot/skills skill with allowed-tools is denied" \
  "$(sk_denies "$(skp "$skr" homegrab)")"
check "#162 AC1: a name found twice is denied if any copy declares allowed-tools" \
  "$(sk_denies "$(skp "$skr" twice)")"
check "#162 AC1: a skill name that can't be resolved is denied" \
  "$(sk_denies "$(skp "$skr" nosuch)")"
check "#162 AC1: a skill name with a path is denied" \
  "$(sk_denies "$(skp "$skr/sub/dir" ../../.github/skills/plain)")"
check "#162 AC1: a skill call with no name is denied" \
  "$(sk_denies "$(jq -nc --arg c "$skr" '{"cwd":$c,"toolName":"skill","toolArgs":"{}"}')")"
check "#162 AC3: foreman.md says skills load instructions and allowed-tools skills are denied" \
  "$(yes_if bash -c 'grep -q "skills load instructions; a skill that pre-approves tools (\`allowed-tools\`) is denied" "$1" && grep -q "\`task\` tool (subagents) stays denied until a live check" "$1"' _ "$ROOT/docs/agents/foreman.md")"
check "#162 AC2: an unknown tool is still denied" \
  "$(denies "$(payload made_up_tool '{"x":"y"}')")"
check "guard: editing scripts/hooks/** is denied" \
  "$(denies "$(payload edit '{"path":"scripts/hooks/copilot-git-guard.sh","old_str":"a","new_str":"b"}')")"
check "guard: creating in .github/hooks/** is denied" \
  "$(denies "$(payload create '{"path":".github/hooks/copilot.json","file_text":"{}"}')")"
check "guard: editing .git/** by absolute path is denied" \
  "$(denies "$(payload edit '{"path":"/x/repo/.git/config","old_str":"a","new_str":"b"}')")"
check "guard: an apply_patch touching scripts/hooks/** is denied" \
  "$(denies "$(payload apply_patch '{"input":"*** Begin Patch\n*** Update File: scripts/hooks/copilot-git-guard.sh\n@@\n-a\n+b\n*** End Patch"}')")"
check "guard: creating ~/.gitconfig (saved aliases) is denied" \
  "$(denies "$(payload create '{"path":"/Users/x/.gitconfig","file_text":"[alias]"}')")"
check "guard: gh api graphql with a plain query is allowed" \
  "$(allows "$(payload bash "$(sh_args 'gh api graphql -f query="query{viewer{login}}"')")")"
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
