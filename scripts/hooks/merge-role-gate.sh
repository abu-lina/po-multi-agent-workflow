#!/usr/bin/env bash
# Claude PreToolUse Bash hook (#139): merges go only through scripts/foreman merge, which checks the
# hard stops, and only the Claude foreman runs it. Every role is denied a direct gh pr merge, a gh api
# merge route and a graphql query from a file. A lane (session started under .worktrees/) or the
# Copilot foreman (FOREMAN_AGENT=copilot) is also denied scripts/foreman merge, gh alias set/import,
# shell git aliases (!...) and GIT_CONFIG_* variables. The words come from lib/gh-git-scan.sh, shared
# with scripts/hooks/copilot-git-guard.sh. Deny: reason on stderr, exit 2; any other exit becomes a deny.
# A speed bump like every hook; the bot token's Write role and the main ruleset are the control.
set -uo pipefail

deny() { echo "MERGE GATE: $1" >&2; exit 2; }
# shellcheck disable=SC2154 # c is assigned inside the trap string
trap 'c=$?; [[ $c -eq 0 || $c -eq 2 ]] || { echo "MERGE GATE: hook failed (exit $c). Denying." >&2; exit 2; }' EXIT

lib="$(dirname "${BASH_SOURCE[0]}")/lib/gh-git-scan.sh"
[[ -f "$lib" ]] || deny "missing $lib. Denying."
# shellcheck source-path=SCRIPTDIR source=lib/gh-git-scan.sh
source "$lib"
command -v jq >/dev/null 2>&1 || deny "jq is missing, so the command can't be read. Denying."
input="$(cat)"
cmd="$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null)" || deny "the payload can't be read. Denying."
# The session's start dir decides the role; the shell's cwd follows cd.
root="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" ||
  deny "not inside a git repository, so the session role is unknown. Denying."
claude_foreman=1
[[ "$root" == */.worktrees/* || "${FOREMAN_AGENT:-}" == copilot ]] && claude_foreman=0
not_yours="only the Claude foreman merges, with scripts/foreman merge after the owner's checkpoint approval. Lanes and the Copilot foreman never merge"

while read -r finding word; do
  case "$finding" in
    gh-pr-merge) deny "a direct gh pr merge skips the hard stops; merges go through scripts/foreman merge. ${not_yours}." ;;
    gh-api-merge | gh-api-file) deny "gh api $word: merges go through scripts/foreman merge, and a query from a file can't be checked." ;;
    foreman-merge) [[ $claude_foreman -eq 1 ]] || deny "scripts/foreman merge: ${not_yours}." ;;
    gh-alias | git-shell-alias | git-config-env)
      [[ $claude_foreman -eq 1 ]] || deny "$finding${word:+ $word} can hide a merge. ${not_yours}." ;;
  esac
done < <(gh_git_scan "$(printf '%s' "$cmd" | tr '[:upper:]' '[:lower:]')")
exit 0
