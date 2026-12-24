#!/usr/bin/env bash
# Tests for #107: lanes must never rename the Rex session.
# Run directly: bash tests/scripts/no-session-rename.test.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/.claude/hooks/no-session-rename.sh"
LANE_SH="$ROOT/scripts/lane.sh"
MSG='the session name belongs to the PO; name the pane instead'

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

# Feed a Bash tool call to the hook; prints stderr, returns the hook's exit code.
run_hook() {
  jq -n --arg c "$1" '{"tool_name":"Bash","tool_input":{"command":$c,"description":"x"}}' |
    bash "$HOOK" 2>&1 >/dev/null
}
blocks() {
  local out rc
  out="$(run_hook "$1")"; rc=$?
  [[ $rc -eq 2 && "$out" == *"$MSG"* ]] && echo 1 || echo 0
}
allows() {
  local rc
  run_hook "$1" >/dev/null; rc=$?
  [[ $rc -eq 0 ]] && echo 1 || echo 0
}

# AC1: any spelling of the call is blocked with the PO message
check "AC1: plain session rename is blocked with the PO message" "$(blocks 'rex session rename lane-107')"
check "AC1: session rename with -- is blocked" "$(blocks 'rex session rename -- lane-107')"
check "AC1: session rename with a flag after rename is blocked" "$(blocks 'rex session rename --json lane-107')"
check "AC1: session rename with a global -s flag is blocked" "$(blocks 'rex -s session:abc session rename lane-107')"
check "AC1: session rename by absolute path is blocked" "$(blocks '/opt/homebrew/bin/rex session rename lane-107')"
check "AC1: session rename after && is blocked" "$(blocks 'cd /tmp && rex session rename lane-107')"
check "AC1: naming a pane is allowed" "$(allows 'rex block rename block:abc lane-107')"
check "AC1: other session commands are allowed" "$(allows 'rex session list --json')"
check "AC1: unrelated commands are allowed" "$(allows 'git status')"
check "AC1: hook is registered as a PreToolUse Bash hook in .claude/settings.json" \
  "$(jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("no-session-rename.sh"))' \
    "$ROOT/.claude/settings.json" >/dev/null 2>&1 && echo 1 || echo 0)"

# AC5: hostile spellings still block
check "AC5: extra spaces between words are blocked" "$(blocks 'rex  session  rename  lane-107')"
check "AC5: inside bash -c is blocked" "$(blocks 'bash -c "rex session rename lane-107"')"
check "AC5: leading env assignment is blocked" "$(blocks 'FOO=1 REX_SESSION=x rex session rename lane-107')"
check "AC5: quotes splitting a word are blocked" "$(blocks "r'e'x se\"ss\"ion ren\\ame lane-107")"
check "AC5: tab and newline separators are blocked" "$(blocks $'rex\tsession \\\n rename lane-107')"
check "AC5: a redirect glued to rename is blocked" "$(blocks 'rex session rename>/dev/null lane-107')"
check "AC5: a substitution glued to rename is blocked" "$(blocks 'rex session rename$(true) lane-107')"
# Known trade-off: the phrase as plain text is blocked too (a false block beats a renamed session).
check "AC5: the phrase inside a quoted argument is blocked" "$(blocks 'echo "rex session rename"')"

# AC2: the lane brief tells the agent to ignore the Rex hook's rename text
brief="$(bash -c 'source "$1"; _lane_prompt 107' _ "$LANE_SH" 2>/dev/null)"
check "AC2: lane brief says to ignore the Rex hook's rename-the-session text" \
  "$(grep -qiE 'ignore the Rex hook.*rename the session' <<< "$brief" && echo 1 || echo 0)"
check "AC2: lane brief says never rename the session" "$(grep -qiE 'never rename the session' <<< "$brief" && echo 1 || echo 0)"

# AC3: lane.md and foreman.md carry the same rule
for doc in lane foreman; do
  f="$ROOT/docs/agents/$doc.md"
  check "AC3: $doc.md says to ignore the Rex hook's rename-the-session text" \
    "$(grep -qiE 'ignore the Rex hook.*rename the session' "$f" && echo 1 || echo 0)"
  check "AC3: $doc.md says never rename the session" "$(grep -qiE 'never rename the session' "$f" && echo 1 || echo 0)"
  check "AC3: $doc.md says lane done and a lane restart never rename or close the session" \
    "$(grep -qiE 'scripts/lane done.*restart.*never rename or close the session' "$f" && echo 1 || echo 0)"
done

# AC4: lane start (resume) and lane done leave the session label alone.
# Stub rex fails and logs on session rename; everything else succeeds.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/rex" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do [[ "$a" == session ]] && s=1; [[ -n "${s:-}" && "$a" == rename ]] && { echo "rename $*" >> "$REX_LOG"; exit 1; }; done
case "$1" in
  split) printf '{"block_ids":["block:lane1"]}\n' ;;
  capture) printf ' Welcome\n────────────\n❯  \n────────────\n' ;;
  send) cat > /dev/null ;;
esac
exit 0
STUB
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo MERGED
STUB
chmod +x "$tmp/bin/rex" "$tmp/bin/gh"
export REX_LOG="$tmp/rex.log"
: > "$REX_LOG"
repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
git -C "$repo" commit -q --allow-empty -m init
printf '.worktrees/\n' > "$repo/.git/info/exclude"
git -C "$repo" worktree add -q "$repo/.worktrees/7107-nr" -b fix/7107-nr
printf 'PORT=47107\nREX_SESSION_ID=session:po\nFOREMAN_BLOCK=block:foreman\nLANE_BLOCK=block:old\n' > "$repo/.worktrees/7107-nr/.env.lane"

lane_env() { (cd "$repo" && PATH="$tmp/bin:$PATH" REX_SESSION=session:po REX_BLOCK=block:foreman bash -c "source \"\$1\"; sleep() { :; }; $1" _ "$LANE_SH" 2>&1); }
out="$(lane_env 'lane 7107 "" claude sonnet')"; rc=$?
check "AC4: lane start (restart) succeeds with the stubbed rex (rc=$rc)" "$([[ $rc -eq 0 ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC4: lane start (restart) never renames the session" "$([[ ! -s "$REX_LOG" ]] && echo 1 || echo 0)"
out="$(lane_env 'lane_done 7107 --force')"; rc=$?
check "AC4: lane done succeeds with the stubbed rex (rc=$rc)" "$([[ $rc -eq 0 ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC4: lane done never renames the session" "$([[ ! -s "$REX_LOG" ]] && echo 1 || echo 0)"

# Fresh lane start: no worktree yet, remote branch already exists in a bare origin.
git init -q --bare "$tmp/origin.git"
git -C "$repo" remote add origin "$tmp/origin.git"
git -C "$repo" push -q origin main main:refs/heads/chore/7108-fresh
git -C "$repo" fetch -q origin
: > "$REX_LOG"
out="$(lane_env 'lane 7108 fresh claude sonnet')"; rc=$?
check "AC4: fresh lane start succeeds with the stubbed rex (rc=$rc)" "$([[ $rc -eq 0 ]] && echo 1 || { echo "$out" >&2; echo 0; })"
check "AC4: fresh lane start never renames the session" "$([[ ! -s "$REX_LOG" ]] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
