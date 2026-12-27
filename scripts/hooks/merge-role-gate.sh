#!/usr/bin/env bash
# Claude PreToolUse Bash hook (#139): only the Claude foreman merges. A lane (session started under
# .worktrees/) or the Copilot foreman (FOREMAN_AGENT=copilot) is denied gh pr merge, gh api merge
# routes, gh alias set/import and scripts/foreman merge. The Claude foreman may run gh pr merge only
# pinned with --match-head-commit, never --admin or --auto, and no gh api merge route.
# Deny: reason on stderr, exit 2. Fails closed when the role can't be read.
# A speed bump like every hook; the bot token's Write role and the main ruleset are the control.
# shortcut: a word scan, not a shell parser; quotes are dropped, so words inside an echo can
# false-block, and variables, eval and $(...) aren't followed. Upgrade: a real parser.
set -uo pipefail

deny() { echo "MERGE GATE: $1" >&2; exit 2; }

input="$(cat)"
command -v jq >/dev/null 2>&1 || deny "jq is missing, so the command can't be read. Denying."
cmd="$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null)" || deny "the payload can't be read. Denying."
# The session's start dir decides the role; the shell's cwd follows cd.
root="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" ||
  deny "not inside a git repository, so the session role is unknown. Denying."
foreman=1
[[ "$root" == */.worktrees/* || "${FOREMAN_AGENT:-}" == copilot ]] && foreman=0
not_yours="only the Claude foreman merges, after the owner's checkpoint approval. Lanes and the Copilot foreman never merge"

# One simple command per line; quotes, backslashes, $ and braces dropped so bash -c "gh pr merge"
# reads as plain words.
segs="$(printf '%s\n' "$cmd" | tr '[:upper:]' '[:lower:]' | tr -d "\"'\\\\\$}{," | tr ';&|()`' '\n\n\n\n\n\n')"
while IFS= read -r seg; do
  read -ra w <<<"$seg" || true
  n=${#w[@]}
  for ((i = 0; i < n; i++)); do
    case "${w[$i]##*/}" in
      foreman)
        [[ "${w[$((i + 1))]:-}" == merge && $foreman -eq 0 ]] && deny "scripts/foreman merge: $not_yours." ;;
      gh)
        j=$((i + 1))
        while [[ $j -lt $n && "${w[$j]}" == -* ]]; do
          case "${w[$j]}" in -r | --repo) j=$((j + 2)) ;; *) j=$((j + 1)) ;; esac
        done
        case "${w[$j]:-}" in
          pr)
            k=$((j + 1)) # gh accepts -R after pr too
            while [[ $k -lt $n && "${w[$k]}" == -* ]]; do
              case "${w[$k]}" in -r | --repo) k=$((k + 2)) ;; *) k=$((k + 1)) ;; esac
            done
            [[ "${w[$k]:-}" == merge ]] || continue
            [[ $foreman -eq 1 ]] || deny "gh pr merge: $not_yours."
            for a in "${w[@]:$k}"; do
              case "$a" in --admin | --auto) deny "gh pr merge $a is never allowed; merge pinned to the reviewed head." ;; esac
            done
            [[ " ${w[*]:$k} " == *" --match-head-commit "* ]] ||
              deny "gh pr merge needs --match-head-commit <reviewed sha>; use scripts/foreman merge." ;;
          alias)
            [[ $foreman -eq 0 && "${w[$((j + 1))]:-}" =~ ^(set|import)$ ]] && deny "gh alias ${w[$((j + 1))]}: $not_yours." ;;
          api)
            # The whole command: a GraphQL query's ( splits the mutation name into another segment.
            [[ "$cmd" =~ [Mm]erge[Pp]ull[Rr]equest|[Aa]uto[Mm]erge ]] && deny "gh api with a merge mutation; use scripts/foreman merge."
            for a in "${w[@]:$j}"; do
              case "$a" in */merge | */merge\?* | */merges | */merges\?*) deny "gh api $a; use scripts/foreman merge." ;; esac
            done ;;
        esac ;;
    esac
  done
done <<<"$segs"
exit 0
