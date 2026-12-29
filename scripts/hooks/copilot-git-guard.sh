#!/usr/bin/env bash
# Copilot preToolUse hook (#151, #152): deny gh pr merge, force-push, saved aliases, edits to the
# hooks and git config, and Copilot tools not on the allowlist. Copilot permission rules match by
# command stem only, so these limits must be a hook there. Takes Copilot's payload (toolArgs as a
# JSON string) or Claude's (tool_input). Deny: deny JSON on stdout and exit 2.
# A speed bump against mistakes, not the control: GitHub credentials and the `main` ruleset stop
# merges and pushes to main (PO decision on #152).
# The gh/git words come from .claude/hooks/lib/gh-git-scan.sh, shared with merge-role-gate.sh (#139);
# its shortcut note applies here. A false block beats a merge.
set -uo pipefail

deny() {
  jq -nc --arg r "COPILOT GUARD: $1 is not allowed. Only the Claude foreman merges; only the foreman force-pushes, with --force-with-lease." \
    '{"permissionDecision":"deny","permissionDecisionReason":$r}' 2>/dev/null ||
    echo '{"permissionDecision":"deny","permissionDecisionReason":"COPILOT GUARD: denied"}'
  echo "COPILOT GUARD: $1 denied" >&2
  exit 2
}
lower() { tr '[:upper:]' '[:lower:]'; }

command -v jq >/dev/null 2>&1 || deny "any command while jq is missing"
input="$(cat)"
tool="$(jq -r '.tool_name // .toolName // empty' <<<"$input" 2>/dev/null | lower)" || deny "a payload the hook could not read"
# Shell text to scan: command and input (write_bash-style tools type into a shell).
cmd="$(jq -r '(.tool_input // (.toolArgs | if type == "string" then (fromjson? // {}) else . end))
  | if type == "object" then [.command, .input] | map(strings) | join("\n") else "" end' <<<"$input" 2>/dev/null | lower)" ||
  deny "a payload the hook could not read"
# Every argument as text, for the protected-path scan; scripts//hooks and scripts/./hooks become scripts/hooks.
args="$(jq -r '(.tool_input // .toolArgs // "") | if type == "string" then . else tojson end' <<<"$input" 2>/dev/null |
  lower | sed -e 's#//*#/#g' -e ':a' -e 's#/\./#/#' -e 'ta')" || deny "a payload the hook could not read"

# Copilot tools not listed here are denied (e.g. write_bash). Claude payloads carry tool_name instead.
if jq -e 'has("toolName")' <<<"$input" >/dev/null 2>&1; then
  case "$tool" in
    bash | read_bash | stop_bash | list_bash | view | create | edit | apply_patch | glob | rg | grep | web_fetch | \
      report_intent | update_todo | think | skill) ;; # skill only loads instructions (#162). task (subagents): denied until a live check proves Copilot hooks their calls (#155)
    *) deny "the ${tool:-unnamed} tool" ;;
  esac
fi

# skill: Copilot 1.0.129 adds a SKILL.md's allowed-tools to the session's approved rules, which skips
# the PO's per-call prompt. Find the name in Copilot's discovery dirs; deny allowed-tools or no match.
# shortcut: matches the folder name, not the frontmatter name, and skips plugin skills, so those are
# denied; any allowed-tools key in the file counts, even outside the frontmatter. Upgrade: a YAML read.
skill_file() {
  [[ -f "$1" ]] || return 0
  found=1
  [[ -r "$1" ]] || deny "skill $name (its SKILL.md can't be read)"
  grep -qiE "allowed[-_]tools[\"'[:space:]]*:" "$1" && deny "skill $name, which pre-approves tools (allowed-tools)"
  return 0
}
if [[ "$tool" == skill ]]; then
  name="$(jq -r '(.toolArgs | if type == "string" then (fromjson? // {}) else . end) | .skill // empty | strings' <<<"$input" 2>/dev/null)"
  [[ "$name" =~ ^[A-Za-z0-9_][A-Za-z0-9._:-]*$ && "$name" != *..* ]] || deny "a skill name that isn't a plain name"
  found=0
  dir="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
  dir="$(cd -P "${dir:-.}" 2>/dev/null && pwd)" || dir=""
  top="$(git -C "${dir:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null)" || top="$dir"
  while [[ -n "$dir" ]]; do # cwd up to the repo root (just cwd outside a repo)
    for s in .github/skills .agents/skills .claude/skills; do skill_file "${dir%/}/$s/$name/SKILL.md"; done
    [[ "$dir" == "$top" || "$dir" == / ]] && break
    dir="${dir%/*}"; dir="${dir:-/}"
  done
  [[ -n "${HOME:-}" ]] && for s in .copilot/skills .agents/skills; do skill_file "$HOME/$s/$name/SKILL.md"; done
  [[ $found -eq 1 ]] || deny "skill $name, which can't be found in the skill folders"
fi
# A shell call whose command we can't extract fails closed.
[[ -z "$cmd" && "$tool" =~ ^(bash|shell|powershell)$ ]] && deny "a shell call the hook could not read"

# Hooks, Copilot config and git config: any tool that can write or run commands stays out.
# No trailing slash: rm -rf scripts/hooks and ln -s scripts/hooks h count too. The bare word hooks
# catches cd scripts && rm hooks/x; git-dir and git-common-dir catch $(git rev-parse --git-common-dir)/config.
protected='(scripts/hooks|\.github/hooks|\.github/copilot|\.claude/hooks|\.claude/settings|\.gitconfig|git-dir|git-common-dir|(^|[^a-z0-9_.-])hooks([^a-z0-9_-]|$)|(^|[^a-z0-9_.-])\.git([^a-z0-9_-]|$))'
case "$tool" in
  view | glob | rg | grep | read | read_bash | list_bash | stop_bash | report_intent | update_todo | think | task | web_fetch | skill) ;;
  *) [[ "$args" =~ $protected ]] && deny "touching ${BASH_REMATCH[1]} with $tool" ;;
esac

# Every finding of the shared gh/git scan is denied here. The lib sits in .claude/hooks/lib/, which
# agents can't write; never source a lane-writable copy.
lib="$(dirname "${BASH_SOURCE[0]}")/../../.claude/hooks/lib/gh-git-scan.sh"
[[ -f "$lib" ]] || deny "any command while $lib is missing"
# shellcheck source=/dev/null # linted on its own in .claude/hooks/lib/
source "$lib"
while read -r finding word; do
  [[ -z "$finding" ]] || deny "${finding//-/ }${word:+ $word}" # gh-pr-merge reads as gh pr merge
done < <(gh_git_scan "$cmd")
exit 0
