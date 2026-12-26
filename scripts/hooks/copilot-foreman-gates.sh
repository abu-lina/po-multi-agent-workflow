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

# Copilot tool -> Claude tool. A file tool whose toolArgs isn't an object fails jq, so it is denied,
# and so is a payload with no tool name. A Claude-shaped payload goes to the gates as it is.
claude="$(jq -c '
  . as $in
  | (.toolArgs | if type == "string" then (fromjson? // .) else . end) as $a
  | (.toolName // "" | ascii_downcase) as $t
  | if has("tool_input") then {tool_name, tool_input}
    elif $t == "" then error("no tool name")
    elif $t == "view" then {tool_name: "Read", tool_input: {file_path: $a.path}}
    elif $t == "create" then {tool_name: "Write", tool_input: {file_path: $a.path, content: $a.file_text}}
    elif $t == "edit" then {tool_name: "Edit", tool_input: {file_path: $a.path}}
    elif $t == "apply_patch" then {tool_name: "apply_patch", tool_input: (if ($a | type) == "object" then $a.input else $a end)}
    elif $t == "bash" then {tool_name: "Bash", tool_input: {command: $a.command}}
    else empty end
  | . + {cwd: $in.cwd}' <<<"$input" 2>/dev/null)" ||
  deny "FOREMAN GATE: the hook could not read this Copilot tool call. Denying."
[[ -n "$claude" ]] || exit 0 # a tool that neither reads nor writes files

gate=foreman-no-code-gate.sh
[[ "$(jq -r .tool_name <<<"$claude")" == Read ]] && gate=foreman-no-read-src-gate.sh
[[ -f "$gates/$gate" ]] || deny "FOREMAN GATE: $gates/$gate is missing. Denying."

# The read gate matches "<root>/src/..." as text, so hand it a clean path: absolute, with ./, ../,
# // and directory symlinks resolved, and lower case below the root on a case-insensitive disk.
p="$(jq -r 'select(.tool_name == "Read") | .tool_input.file_path // empty' <<<"$claude")"
if [[ -n "$p" ]]; then
  cwd="$(jq -r '.cwd // empty' <<<"$claude")"
  [[ "$p" == /* ]] || p="${cwd:-$PWD}/$p"
  d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" && p="${d%/}/$(basename "$p")"
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
  if [[ -n "$root" && -e "$root/.GIT" ]]; then
    lp="$(tr '[:upper:]' '[:lower:]' <<<"$p")" lr="$(tr '[:upper:]' '[:lower:]' <<<"$root")"
    [[ "$lp" == "$lr"/* ]] && p="$root/${lp#"$lr"/}"
  fi
  claude="$(jq -c --arg p "$p" '.tool_input.file_path = $p' <<<"$claude")"
fi

# stdout and stderr apart: stray stderr (a locale warning) at exit 0 is not a deny.
errf="$(mktemp)" || deny "FOREMAN GATE: mktemp failed. Denying."
trap 'rm -f "$errf"' EXIT
out="$(bash "$gates/$gate" <<<"$claude" 2>"$errf")"; rc=$?
err="$(head -c 1000 "$errf")"
[[ $rc -eq 0 && -z "$out" ]] && exit 0
# Anything else denies: a gate deny, a gate failure (exit 2 + stderr) or output we don't expect.
reason="$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out" 2>/dev/null)" || reason=""
deny "${reason:-${out:-${err:-FOREMAN GATE: $gate failed (exit $rc). Denying.}}}"
