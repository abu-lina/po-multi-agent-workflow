#!/usr/bin/env bash
# Copilot preToolUse hook (#155): run the Claude foreman gates on Copilot's payload.
# Copilot sends toolName/toolArgs (a JSON string); the gates read Claude's tool_name/tool_input and
# deny with hookSpecificOutput at exit 0, which Copilot ignores. This maps the payload, runs the
# gates unchanged, and turns any deny or gate failure into a top-level permissionDecision + exit 2.
# Lanes pass: the gates allow everything inside .worktrees/.
# A speed bump like every hook; GitHub credentials and the main ruleset are the merge control.
set -uo pipefail

deny() {
  jq -nc --arg r "${1:0:1000}" '{"permissionDecision":"deny","permissionDecisionReason":$r}' 2>/dev/null ||
    echo '{"permissionDecision":"deny","permissionDecisionReason":"FOREMAN GATE: denied"}'
  echo "${1:0:1000}" >&2
  exit 2
}

command -v jq >/dev/null 2>&1 || deny "FOREMAN GATE: jq is not installed. Denying until it is."
gates="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.claude/hooks" 2>/dev/null && pwd)" ||
  deny "FOREMAN GATE: .claude/hooks not found next to scripts/hooks. Denying."
input="$(cat)"
# The gates find the repo from where the session started, not from the hook's cwd.
proj="${CLAUDE_PROJECT_DIR:-$PWD}"
root="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || root=""

# Copilot tool -> Claude tool. A file tool whose toolArgs isn't an object fails jq, so it is denied,
# and so is a payload with no Copilot tool name.
claude="$(jq -c '
  . as $in
  | (.toolArgs | if type == "string" then (fromjson? // .) else . end) as $a
  | (.toolName // "" | ascii_downcase) as $t
  | if $t == "" then error("no tool name")
    elif $t == "view" then {tool_name: "Read", tool_input: {file_path: $a.path}}
    elif $t == "create" then {tool_name: "Write", tool_input: {file_path: $a.path, content: $a.file_text}}
    elif $t == "edit" then {tool_name: "Edit", tool_input: {file_path: $a.path}}
    elif $t == "apply_patch" then {tool_name: "apply_patch", tool_input: (if ($a | type) == "object" then $a.input else $a end)}
    elif $t == "bash" then {tool_name: "Bash", tool_input: {command: $a.command}}
    else empty end
  | . + {cwd: $in.cwd}' <<<"$input" 2>/dev/null)" ||
  deny "FOREMAN GATE: the hook could not read this Copilot tool call. Denying."
[[ -n "$claude" ]] || exit 0 # a tool that neither reads nor writes files
tool="$(jq -r .tool_name <<<"$claude")"
cwd="$(jq -r '.cwd // empty' <<<"$claude")"

# real_path P: P as an absolute physical path; a symlinked file and symlinked directories are followed.
real_path() {
  local p="$1" t d n=0
  [[ "$p" == /* ]] || p="${cwd:-$proj}/$p"
  while [[ -L "$p" ]]; do
    n=$((n + 1)); [[ $n -le 40 ]] || break
    t="$(readlink "$p")" || break
    [[ "$t" == /* ]] || t="$(dirname "$p")/$t"
    p="$t"
  done
  d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" && p="${d%/}/$(basename "$p")"
  printf '%s\n' "$p"
}
# True if path $1 names scripts/hooks/ or .github/hooks/ (any case, // and /./ collapsed).
hook_path() {
  local l
  l="$(tr '[:upper:]' '[:lower:]' <<<"$1" | sed -e 's#//*#/#g' -e ':a' -e 's#/\./#/#' -e 'ta')"
  [[ "$l" =~ (^|/)(scripts|\.github)/hooks(/|$) ]]
}

# The no-code gate allows scripts/ and .github/, but the hooks there are the owner's.
case "$tool" in
  Write | Edit) targets="$(jq -r '.tool_input.file_path // empty' <<<"$claude")" ;;
  apply_patch) targets="$(jq -r '.tool_input | strings | split("\n")[]
    | select(test("^\\*\\*\\* (Add File|Update File|Delete File|Move to): ")) | sub("^\\*\\*\\* [A-Za-z ]+: "; "")' <<<"$claude")" ;;
  *) targets="" ;;
esac
while IFS= read -r t; do
  [[ -n "$t" ]] || continue
  if hook_path "$t" || hook_path "$(real_path "$t")"; then
    deny "FOREMAN GATE: $t is a hook file (scripts/hooks/ or .github/hooks/). The owner changes hooks."
  fi
done <<<"$targets"

gate=foreman-no-code-gate.sh
if [[ "$tool" == Read ]]; then
  gate=foreman-no-read-src-gate.sh
  # The read gate matches "<root>/src/..." as text, so hand it an absolute, physical path, lower
  # case below the root on a case-insensitive disk. A relative path can't be judged: Copilot's bash
  # keeps its own cwd between calls, so the payload cwd may not be where the path starts.
  p="$(jq -r '.tool_input.file_path // empty' <<<"$claude")"
  [[ -n "$p" ]] || deny "FOREMAN GATE: view needs a path. Denying."
  [[ "$p" == /* ]] || deny "FOREMAN GATE: view needs an absolute path; $p is relative. Denying."
  p="$(real_path "$p")"
  if [[ -n "$root" && -e "$root/.GIT" ]]; then
    lp="$(tr '[:upper:]' '[:lower:]' <<<"$p")" lr="$(tr '[:upper:]' '[:lower:]' <<<"$root")"
    [[ "$lp" == "$lr"/* ]] && p="$root/${lp#"$lr"/}"
  fi
  claude="$(jq -c --arg p "$p" '.tool_input.file_path = $p' <<<"$claude")"
elif [[ "$tool" == Bash && -n "$root" ]]; then
  # Same reason for bash: the shell's cwd is unknown. A cwd under .worktrees/ that doesn't exist makes
  # the gate deny every relative write target; absolute paths and an absolute cd still work.
  claude="$(jq -c --arg c "$root/.worktrees/.copilot-shell-cwd-unknown" '.cwd = $c' <<<"$claude")"
fi
[[ -f "$gates/$gate" ]] || deny "FOREMAN GATE: $gates/$gate is missing. Denying."

# stdout and stderr apart: stray stderr (a locale warning) at exit 0 is not a deny.
errf="$(mktemp)" || deny "FOREMAN GATE: mktemp failed. Denying."
trap 'rm -f "$errf"' EXIT
out="$(cd "$proj" && bash "$gates/$gate" <<<"$claude" 2>"$errf")"; rc=$?
err="$(head -c 1000 "$errf")"
[[ $rc -eq 0 && -z "$out" ]] && exit 0
# Anything else denies: a gate deny, a gate failure (exit 2 + stderr) or output we don't expect.
reason="$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out" 2>/dev/null)" || reason=""
deny "${reason:-${out:-${err:-FOREMAN GATE: $gate failed (exit $rc). Denying.}}}"
