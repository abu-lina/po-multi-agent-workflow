#!/usr/bin/env bash
# PreToolUse gate (Write|Edit|MultiEdit): block writing lane-brief*.md unless ui-taste was invoked.
# Fails open: when this script runs but breaks, the edit goes through with a visible warning.
# When the script can't be found, the settings.json command denies every Write/Edit (#137).
# Exception: a lane-brief write where the git dir can't be found is denied, not skipped (#1126).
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

root="$(git -C "${CLAUDE_PROJECT_DIR:-.}" rev-parse --show-toplevel 2>/dev/null || git rev-parse --show-toplevel 2>/dev/null || pwd)"
# Inside .git/ (owner-only), not /tmp (world-writable, predictable). Ignored after 8 h so an old session can't satisfy it.
gitdir="$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null)" ||
  { tool_paths_deny "UI-TASTE GATE: cannot locate the git directory for the ui-taste sentinel (not a git repo or unsafe ownership). Fix the checkout, then retry the lane-brief write."; exit 0; }
sentinel="$gitdir/ui-taste-invoked"

# Only a positive match allows: a find error leaves the output empty and falls through to deny.
[[ -f "$sentinel" && -n "$(find "$sentinel" -mmin -480 2>/dev/null)" ]] && exit 0

# Shell-quoted: the agent runs this hint as written, and a path may hold spaces or metacharacters.
printf -v hint_path '%q' "$sentinel"

jq -n --arg s "$hint_path" \
  '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":("ui-taste must be invoked before writing a lane brief. Run the ui-taste skill first, then: touch " + $s)}}'
exit 0
