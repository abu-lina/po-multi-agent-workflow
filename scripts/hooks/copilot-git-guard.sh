#!/usr/bin/env bash
# Copilot preToolUse hook (#151): deny gh pr merge, force-push and push to main. Copilot permission
# rules match by command stem only, so these limits must be a hook there. Takes Copilot's payload
# (toolArgs as a JSON string) or Claude's (tool_input). Deny: deny JSON on stdout and exit 2.
# shortcut: a word scan, not a shell parser; quotes are dropped, so the words inside an echo or a
# commit message can false-block. A false block beats a merge. Upgrade: a real parser.
set -uo pipefail

deny() {
  jq -nc --arg r "COPILOT GUARD: $1 is not allowed. The owner merges; only the foreman force-pushes, with --force-with-lease." \
    '{"permissionDecision":"deny","permissionDecisionReason":$r}' 2>/dev/null ||
    echo '{"permissionDecision":"deny","permissionDecisionReason":"COPILOT GUARD: denied"}'
  echo "COPILOT GUARD: $1 denied" >&2
  exit 2
}

command -v jq >/dev/null 2>&1 || deny "any command while jq is missing"
cmd="$(jq -r '.tool_input.command // (.toolArgs | if type == "string" then (fromjson? // {}) else . end | .command) // empty' 2>/dev/null)" ||
  deny "a command the hook could not read"

# One simple command per line; quotes and backslashes dropped so bash -c "git push -f" is seen.
segs="$(printf '%s\n' "$cmd" | tr -d "\"'\\\\" | tr ';&|()`' '[\n*]')"

check_push() { # words after "push"
  local w
  for w in "$@"; do
    case "$w" in
      --force-with-lease* | --force-if-includes) ;;
      --force | --force=* | --mirror* | --delete* | +* | main | *:main | *refs/heads/main*) deny "git push $w" ;;
      --*) ;;
      -*[fd]*) deny "git push $w" ;;
    esac
  done
}

while IFS= read -r seg; do
  read -ra words <<<"$seg" || true
  n=${#words[@]}
  for ((i = 0; i < n; i++)); do
    case "${words[$i]##*/}" in
      git)
        j=$((i + 1))
        while [[ $j -lt $n && "${words[$j]}" == -* ]]; do
          case "${words[$j]}" in -C | -c) j=$((j + 2)) ;; *) j=$((j + 1)) ;; esac
        done
        [[ "${words[$j]:-}" == push ]] && check_push "${words[@]:$((j + 1))}" ;;
      gh)
        j=$((i + 1))
        while [[ $j -lt $n && "${words[$j]}" == -* ]]; do
          case "${words[$j]}" in -R | --repo) j=$((j + 2)) ;; *) j=$((j + 1)) ;; esac
        done
        [[ "${words[$j]:-} ${words[$((j + 1))]:-}" == "pr merge" ]] && deny "gh pr merge"
        if [[ "${words[$j]:-}" == api ]]; then
          for w in "${words[@]:$j}"; do [[ "$w" == */merge ]] && deny "gh api .../merge"; done
        fi ;;
    esac
  done
done <<<"$segs"
exit 0
