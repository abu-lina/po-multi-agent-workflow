#!/usr/bin/env bash
# PreToolUse Bash: block renaming the Rex session (#107). One session per product holds the
# foreman and every lane; the Rex SessionStart hook tells each claude to rename it.
set -uo pipefail

input=$(cat)
# Without jq, scan the raw JSON: a false block beats a renamed session.
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null) || cmd="$input"

# Drop quotes and backslashes so r'e'x, "rex ..." inside bash -c and line continuations
# read as plain words, then fold all whitespace to single spaces.
# shortcut: a word built at runtime ($(echo rex), variables) is not caught; the docs and
# lane brief carry the rule for that case.
flat=$(printf '%s' "$cmd" | tr -d "'\"\\\\" | tr -s '[:space:]' ' ')
flag='( +-[^ ]*( +[^- ][^ ]*)?)*'
if [[ "$flat" =~ (^|[^[:alnum:]_.-])rex$flag\ +session$flag\ +rename($|[^[:alnum:]_-]) ]]; then
  echo "Blocked: the session name belongs to the PO; name the pane instead (rex block rename)." >&2
  exit 2
fi
exit 0
