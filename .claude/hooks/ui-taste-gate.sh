#!/usr/bin/env bash
# PreToolUse gate (Write|Edit|MultiEdit): block writing lane-brief*.md unless ui-taste was invoked.
# Fails open: when the hook itself is broken the edit goes through with a visible warning.
set -euo pipefail

# systemMessage is shown to the user; printf, not jq, so it works when jq is the thing missing.
warn_open() { printf '{"systemMessage":"UI-TASTE GATE: %s; lane-brief check skipped."}\n' "$1"; exit 0; }
# shellcheck disable=SC2154 # code is assigned inside the trap string
trap 'code=$?; [[ $code -eq 0 ]] || warn_open "hook failed (exit $code)"' EXIT

command -v jq >/dev/null 2>&1 || warn_open "jq is not installed"
lib="$(dirname "${BASH_SOURCE[0]}")/lib/tool-paths.sh"
[[ -f "$lib" ]] || warn_open "lib/tool-paths.sh is missing"
# shellcheck source-path=SCRIPTDIR source=lib/tool-paths.sh
source "$lib"

tool_paths_gate "$(cat)" "UI-TASTE GATE"

# Only gate lane-brief*.md files (any target path of the edit)
gated=0
shopt -s nocasematch # APFS is case-insensitive: Lane-Brief.md is the same file
for file_path in "${TOOL_PATHS[@]}"; do
  [[ "${file_path##*/}" =~ ^lane-brief.*\.md$ ]] && gated=1
done
shopt -u nocasematch
[[ $gated -eq 1 ]] || exit 0

root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
repo_name="$(basename "$root")"
repo_name="${repo_name//[^a-zA-Z0-9_-]/}"
sentinel="/tmp/.${repo_name}-ui-taste-invoked"

[[ -f "$sentinel" ]] && exit 0

jq -n --arg r "$repo_name" \
  '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":("ui-taste must be invoked before writing a lane brief. Run the ui-taste skill first, then: touch /tmp/." + $r + "-ui-taste-invoked")}}'
exit 0
