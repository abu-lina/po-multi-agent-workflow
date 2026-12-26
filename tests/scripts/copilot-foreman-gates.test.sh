#!/usr/bin/env bash
# Tests for #155: the foreman gates under Copilot (scripts/hooks/copilot-foreman-gates.sh), the
# Claude gate output pinned byte for byte, and the Copilot foreman docs.
# Run directly: bash tests/scripts/copilot-foreman-gates.test.sh
# The gates run in a throwaway repo (copies of the hooks), never against this checkout.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
unset CLAUDE_PROJECT_DIR GIT_DIR GIT_WORK_TREE

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd -P "$tmp" && pwd -P)" # git reports physical paths

repo="$tmp/repo"
git init -q --initial-branch=main "$repo"
mkdir -p "$repo/.claude" "$repo/scripts/hooks" "$repo/.github/hooks" "$repo/src" "$repo/docs/agents"
cp -R "$ROOT/.claude/hooks" "$repo/.claude/"
cp "$ROOT/scripts/hooks/copilot-foreman-gates.sh" "$repo/scripts/hooks/" 2>/dev/null
cp "$ROOT/.github/hooks/copilot.json" "$repo/.github/hooks/"
echo 'export const a = 1' > "$repo/src/a.ts"
echo doc > "$repo/docs/agents/x.md"
printf '.worktrees/\n' > "$repo/.gitignore"
git -C "$repo" add . >/dev/null 2>&1
git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m init
lane="$repo/.worktrees/9155-x"
git -C "$repo" worktree add -q "$lane" -b feat/9155-x
norepo="$tmp/norepo"; mkdir -p "$norepo"

# Copilot's payload: toolArgs is a JSON string.
cp_payload() { jq -nc --arg t "$1" --arg c "$2" --argjson a "$3" '{"timestamp":1,"cwd":$c,"toolName":$t,"toolArgs":($a|tojson)}'; }
# pa PATH [JSON]: toolArgs with a path, built by jq (bash 3.2 misparses escaped quotes inside "$(...)").
pa() { local x='{}'; [[ $# -gt 1 ]] && x="$2"; jq -nc --arg p "$1" --argjson x "$x" '{path: $p} + $x'; }
OUT="" RC=0
adapter() { OUT="$(cd "$1" && bash "$repo/scripts/hooks/copilot-foreman-gates.sh" <<<"$2" 2>/dev/null)"; RC=$?; }
denied() { [[ $RC -eq 2 && "$(jq -r '.permissionDecision // empty' <<<"$OUT" 2>/dev/null)" == deny &&
  "$(jq -r '.permissionDecisionReason // empty' <<<"$OUT" 2>/dev/null)" == *GATE* ]]; }
allowed() { [[ $RC -eq 0 ]] && ! grep -q deny <<<"$OUT"; }

# --- AC1: Copilot reads product code / writes code / hits a denied path -> denied ----------
adapter "$repo" "$(cp_payload view "$repo" "$(pa "$repo/src/a.ts")")"
check "AC1: Copilot view of src/ in the main checkout is denied (exit 2, top-level permissionDecision)" "$(yes_if denied)"
adapter "$repo" "$(cp_payload view "$repo" '{"path":"src/a.ts"}')"
check "AC1: Copilot view of a relative src/ path is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload view "$repo" '{"path":"./src/a.ts"}')"
check "AC1: Copilot view of ./src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload view "$repo" "$(pa "$repo//src/a.ts")")"
check "AC1: Copilot view of <repo>//src/ is denied" "$(yes_if denied)"
adapter "$repo/docs" "$(cp_payload view "$repo/docs" '{"path":"../src/a.ts"}')"
check "AC1: Copilot view of ../src/ from a subfolder is denied" "$(yes_if denied)"
if [[ -e "$repo/.GIT" ]]; then # case-insensitive disk (APFS)
  adapter "$repo" "$(cp_payload view "$repo" "$(pa "$repo/SRC/a.ts")")"
  check "AC1: Copilot view of SRC/ on a case-insensitive disk is denied" "$(yes_if denied)"
fi
adapter "$repo" "$(cp_payload Edit "$repo" "$(pa "$repo/src/a.ts" '{"old_str":"1","new_str":"2"}')")"
check "AC1: a tool name in another case (Edit) is still gated" "$(yes_if denied)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"cwd":$c,"toolArgs":"{}"}')"
check "AC1: a payload without a tool name is denied" "$(yes_if denied)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"cwd":$c,"tool_name":"Write","tool_input":{"file_path":"src/a.ts"}}')"
check "AC1: a Claude-shaped payload reaching the Copilot hook is still gated" "$(yes_if denied)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"cwd":$c,"tool_name":"Read","tool_input":{"file_path":"src/a.ts"}}')"
check "AC1: a Claude-shaped Read of src/ reaching the Copilot hook is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload view "$repo" "$(pa "$repo/docs/agents/x.md")")"
check "AC1: Copilot view of docs/agents/ is allowed" "$(yes_if allowed)"
adapter "$repo" "$(cp_payload create "$repo" "$(pa "$repo/src/new.ts" '{"file_text":"x"}')")"
check "AC1: Copilot create in src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload edit "$repo" "$(pa "$repo/src/a.ts" '{"old_str":"1","new_str":"2"}')")"
check "AC1: Copilot edit of src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload edit "$repo" "$(pa "$repo/docs/agents/x.md" '{"old_str":"doc","new_str":"d"}')")"
check "AC1: Copilot edit of docs/agents/ is allowed" "$(yes_if allowed)"
adapter "$repo" "$(cp_payload apply_patch "$repo" '{"input":"*** Begin Patch\n*** Update File: src/a.ts\n@@\n-a\n+b\n*** End Patch"}')"
check "AC1: Copilot apply_patch on src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"timestamp":1,"cwd":$c,"toolName":"apply_patch","toolArgs":"*** Begin Patch\n*** Add File: src/b.ts\n+x\n*** End Patch"}')"
check "AC1: Copilot apply_patch with raw patch text in toolArgs is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload apply_patch "$repo" '{"input":"*** Begin Patch\n*** Update File: docs/agents/x.md\n@@\n-doc\n+d\n*** End Patch"}')"
check "AC1: Copilot apply_patch ({input}) on docs/agents/ is allowed (the mapping reads the patch)" "$(yes_if allowed)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"timestamp":1,"cwd":$c,"toolName":"apply_patch","toolArgs":"*** Begin Patch\n*** Add File: docs/agents/y.md\n+x\n*** End Patch"}')"
check "AC1: Copilot apply_patch (raw text) on docs/agents/ is allowed" "$(yes_if allowed)"
adapter "$repo" "$(jq -nc --arg c "$repo" --arg p "$repo/src/a.ts" '{"cwd":$c,"toolName":"view","toolArgs":{"path":$p}}')"
check "AC1: toolArgs as an object: view of src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(jq -nc --arg c "$repo" --arg p "$repo/docs/agents/z.md" '{"cwd":$c,"toolName":"create","toolArgs":{"path":$p,"file_text":"x"}}')"
check "AC1: toolArgs as an object: create in docs/agents/ is allowed" "$(yes_if allowed)"
# A gate that warns on stderr but allows (exit 0, no stdout) must not deny.
mkdir -p "$tmp/noisy/scripts/hooks" "$tmp/noisy/.claude/hooks"
cp "$repo/scripts/hooks/copilot-foreman-gates.sh" "$tmp/noisy/scripts/hooks/" 2>/dev/null
printf '#!/usr/bin/env bash\necho "setlocale: warning" >&2\nexit 0\n' > "$tmp/noisy/.claude/hooks/foreman-no-code-gate.sh"
OUT="$(cd "$repo" && bash "$tmp/noisy/scripts/hooks/copilot-foreman-gates.sh" <<<"$(cp_payload create "$repo" "$(pa "$repo/docs/agents/n.md" '{"file_text":"x"}')")" 2>/dev/null)"; RC=$?
check "AC1: stderr noise from a gate that allows does not deny" "$(yes_if allowed)"
adapter "$repo" "$(cp_payload bash "$repo" '{"command":"echo x > src/a.ts"}')"
check "AC1: Copilot bash writing to src/ is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload bash "$repo" '{"command":"git status"}')"
check "AC1: Copilot bash git status is allowed" "$(yes_if allowed)"
adapter "$repo" "$(cp_payload create "$repo" "$(pa "$repo/.claude/hooks/x.sh" '{"file_text":"x"}')")"
check "AC1: Copilot create in .claude/hooks/ (denied path) is denied" "$(yes_if denied)"
adapter "$repo" "$(cp_payload report_intent "$repo" '{"intent":"x"}')"
check "AC1: a Copilot tool that neither reads nor writes files is allowed" "$(yes_if allowed)"
adapter "$lane" "$(cp_payload create "$lane" "$(pa "$lane/src/a.ts" '{"file_text":"x"}')")"
check "AC1: a lane worktree is never gated" "$(yes_if allowed)"
adapter "$repo" "$(jq -nc --arg c "$repo" '{"timestamp":1,"cwd":$c,"toolName":"edit","toolArgs":"{not json"}')"
check "AC1: an unreadable Copilot edit payload is denied (fails closed)" "$(yes_if denied)"
adapter "$norepo" "$(cp_payload create "$norepo" "$(pa "$norepo/a.ts" '{"file_text":"x"}')")"
check "AC1: a gate that fails (exit 2, outside a repo) becomes a Copilot deny" "$(yes_if denied)"

# The wiring Copilot runs: the .github/hooks/copilot.json entry for this adapter.
wire="$(jq -r '.hooks.preToolUse[].bash | select(contains("copilot-foreman-gates.sh"))' "$repo/.github/hooks/copilot.json")"
check "AC1: .github/hooks/copilot.json runs copilot-foreman-gates.sh on preToolUse" "$(yes_if test -n "$wire")"
OUT="$(cd "$repo" && bash -c "$wire" <<<"$(cp_payload view "$repo" '{"path":"src/a.ts"}')" 2>/dev/null)"; RC=$?
check "AC1: the copilot.json hook command denies a view of src/" "$(yes_if denied)"
mv "$repo/scripts/hooks/copilot-foreman-gates.sh" "$tmp/moved.sh"
OUT="$(cd "$repo" && bash -c "$wire" <<<"$(cp_payload view "$repo" '{"path":"docs/x.md"}')" 2>/dev/null)"; RC=$?
check "AC1: with the adapter missing, the copilot.json hook command denies" "$(yes_if denied)"
mv "$tmp/moved.sh" "$repo/scripts/hooks/copilot-foreman-gates.sh"

# --- AC2: Claude's payload -> gate output and exit codes byte for byte unchanged ------------
claude_gate() { # gate dir json -> "<stdout>rc=<n>"
  (cd "$2" && printf '%s' "$3" | bash "$repo/.claude/hooks/$1" 2>/dev/null; echo "rc=$?")
}
nocode_write='{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "FOREMAN GATE: You are running in the main checkout (foreman role). Editing implementation files is not allowed. Use scripts/lane start <issue> <slug> to open a lane, then let the lane agent do the work. Allowed edits: docs/agents/, docs/ai/, docs/adr/, scripts/, .claude/ (except hooks/ and settings*.json), reference/, .github/, AGENTS.md, root *.md files, .worktrees/*/.review-results/, and ~/.claude/projects/*/memory/."
  }
}
rc=0'
nocode_bash='{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "FOREMAN GATE: this Bash command writes to src/a.ts (product code, hooks, settings or .worktrees/). The foreman does not write code: open a lane with scripts/lane start <issue> <slug>."
  }
}
rc=0'
readsrc='{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "FOREMAN GATE: You are the foreman (main checkout). Reading implementation source files (src/, app/, components/, lib/, etc.) is not allowed. The foreman coordinates; it never reads product code. To work on an issue: scripts/lane start <issue> <slug>. Permitted reads: AGENTS.md, docs/agents/, docs/ai/, docs/adr/, scripts/, .claude/, reference/."
  }
}
rc=0'
check "AC2: Claude Write of src/ -> no-code gate output unchanged" \
  "$(yes_if test "$(claude_gate foreman-no-code-gate.sh "$repo" '{"tool_name":"Write","tool_input":{"file_path":"src/a.ts","content":"x"}}')" == "$nocode_write")"
check "AC2: Claude Bash write to src/ -> no-code gate output unchanged" \
  "$(yes_if test "$(claude_gate foreman-no-code-gate.sh "$repo" '{"tool_name":"Bash","tool_input":{"command":"echo x > src/a.ts"}}')" == "$nocode_bash")"
check "AC2: Claude Write of docs/agents/ -> allowed, no output, exit 0" \
  "$(yes_if test "$(claude_gate foreman-no-code-gate.sh "$repo" '{"tool_name":"Write","tool_input":{"file_path":"docs/agents/x.md","content":"x"}}')" == "rc=0")"
check "AC2: Claude Write outside a repo -> exit 2, no stdout" \
  "$(yes_if test "$(claude_gate foreman-no-code-gate.sh "$norepo" '{"tool_name":"Write","tool_input":{"file_path":"a.md","content":"x"}}')" == "rc=2")"
check "AC2: Claude Read of src/ -> read-src gate output unchanged" \
  "$(yes_if test "$(claude_gate foreman-no-read-src-gate.sh "$repo" '{"tool_name":"Read","tool_input":{"file_path":"src/a.ts"}}')" == "$readsrc")"
check "AC2: Claude Read of docs/ -> allowed, no output, exit 0" \
  "$(yes_if test "$(claude_gate foreman-no-read-src-gate.sh "$repo" '{"tool_name":"Read","tool_input":{"file_path":"docs/x.md"}}')" == "rc=0")"
check "AC2: .claude/settings.json does not wire the Copilot adapter" \
  "$(yes_if bash -c '! grep -q copilot-foreman-gates "$1"' _ "$ROOT/.claude/settings.json")"

# --- AC3: AGENTS.md points a Copilot foreman at the Copilot section in foreman.md -----------
agents="$(cat "$ROOT/AGENTS.md")"
check "AC3: AGENTS.md has a Copilot-foreman pointer to docs/agents/foreman.md" \
  "$(yes_if grep -qiE 'copilot.*foreman.*docs/agents/foreman\.md' <<<"$agents")"
check "AC3: AGENTS.md keeps the Claude lane rule (lanes are Claude Code only)" \
  "$(yes_if grep -qF 'Lane agents are Claude Code only.' <<<"$agents")"

# --- AC4: the Copilot section in foreman.md ---------------------------------------------------
section="$(awk '/^## /{on = ($0 ~ /Copilot foreman/)} on' "$ROOT/docs/agents/foreman.md")"
check "AC4: foreman.md has a Copilot foreman section" "$(yes_if test -n "$section")"
check "AC4: the section has idea detection as a written rule" "$(yes_if grep -qi 'idea detection' <<<"$section")"
check "AC4: the section covers scripts/foreman review" "$(yes_if grep -qF 'scripts/foreman review' <<<"$section")"
check "AC4: the section covers scripts/foreman merge-card" "$(yes_if grep -qF 'scripts/foreman merge-card' <<<"$section")"
check "AC4: the section says hooks are speed bumps" "$(yes_if grep -qi 'speed bump' <<<"$section")"
check "AC4: the section names GitHub as the real merge control" "$(yes_if grep -qiE 'github.*(merge|ruleset)' <<<"$section")"

# --- AC5: a new setup decision narrows 20-21 for the Copilot foreman ------------------------
decision="$(grep -E '^[0-9]+\. ' "$ROOT/docs/agents/setup-decisions.md" | grep -F 'Copilot foreman' | grep -E 'narrows decisions 20.21')"
check "AC5: setup-decisions.md has a decision that narrows 20-21 for the Copilot foreman" "$(yes_if test -n "$decision")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
