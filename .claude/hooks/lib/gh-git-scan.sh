# shellcheck shell=bash
# Shared gh/git word scan (#139) for .claude/hooks/merge-role-gate.sh and
# scripts/hooks/copilot-git-guard.sh. It only reports; each hook decides what to deny.
#
# gh_git_scan <lowercased command text> prints one finding per line:
#   gh-pr-merge                gh pr merge (any -R placement)
#   gh-alias <set|import>      gh alias set/import (an alias can hide any gh command)
#   gh-api-merge <word>        gh api merge route, or a merge / auto-merge mutation
#   gh-api-file <word>         gh api graphql query read from a file (can't be scanned)
#   foreman-merge              scripts/foreman merge
#   git-push <word>            git push force, mirror or delete flag, or a +/: refspec
#   git-config <key>           git -c / git config of alias.*, remote.*.push*, remote.*.mirror*, include*
#   git-shell-alias <key>      a git alias that runs a shell command (!...)
#   git-config-env             GIT_CONFIG_* variables (they can define aliases)
#   subst                      $(...), backticks or xargs next to git/gh
#
# Backslash-newline is joined first; then quotes, backslashes, $ and brace chars are dropped so
# bash -c "gh pr merge", $'--force' and {-f,} read as plain words.
# shortcut: a word scan, not a shell parser; words inside an echo or a commit message can match, and
# variables, eval and $(...) aren't followed. Upgrade to a real parser when a merge or push gets past it.

# First index at or after $1 that isn't a flag; -r/--repo take a value. Reads the caller's words and n.
_ggs_skip_flags() {
  local j=$1
  while [[ $j -lt $n && "${words[$j]}" == -* ]]; do
    case "${words[$j]}" in -r | --repo) j=$((j + 2)) ;; *) j=$((j + 1)) ;; esac
  done
  echo "$j"
}

# $1 = a config word (key or key=value), $2 = the word after it (the value in git config form).
_ggs_cfg() {
  local key="${1%%=*}" val="$2"
  [[ "$1" == *=* ]] && val="${1#*=}"
  case "$key" in alias.* | remote.*.push* | remote.*.mirror* | include.* | includeif.*) echo "git-config $key" ;; esac
  if [[ "$key" == alias.* && "$val" == '!'* ]]; then echo "git-shell-alias $key"; fi
}

# One word after "push"; git takes unique prefixes, so --forc, --mirr and --dele count.
_ggs_push() {
  case "$1" in
    --force-with-lease* | --force-if-includes | --follow-tags | --dry-run) ;;
    --f* | --mi* | --d* | +* | :*) echo "git-push $1" ;; # :branch deletes it
    --*) ;;
    -*[fd]*) echo "git-push $1" ;;
  esac
}

gh_git_scan() {
  local cmd="$1" nl=$'\\\n' seg n i j k w
  local -a words
  cmd="${cmd//"$nl"/}"
  [[ "$cmd" == *git_config_* ]] && echo git-config-env
  # The segment split below cuts $(...), backticks and pipes off the git/gh words, so arguments built
  # that way are never seen; report the forms.
  if [[ "$cmd" =~ (^|[^a-z0-9_.-])(git|gh)([^a-z0-9_-]|$) ]] &&
    [[ "$cmd" == *\$\(* || "$cmd" == *\`* || "$cmd" =~ (^|[^a-z0-9_-])xargs([^a-z0-9_-]|$) ]]; then
    echo subst
  fi
  while IFS= read -r seg; do
    read -ra words <<<"$seg" || true
    n=${#words[@]}
    for ((i = 0; i < n; i++)); do
      case "${words[$i]##*/}" in
        foreman) [[ "${words[$((i + 1))]:-}" == merge ]] && echo foreman-merge ;;
        git)
          j=$((i + 1))
          while [[ $j -lt $n && "${words[$j]}" == -* ]]; do
            case "${words[$j]}" in
              -c | --config-env) _ggs_cfg "${words[$((j + 1))]:-}" ""; j=$((j + 2)) ;; # -c is also -C, lowered
              -c?*) _ggs_cfg "${words[$j]#-c}" ""; j=$((j + 1)) ;;
              --config-env=*) _ggs_cfg "${words[$j]#--config-env=}" ""; j=$((j + 1)) ;;
              --git-dir | --work-tree | --namespace) j=$((j + 2)) ;;
              *) j=$((j + 1)) ;;
            esac
          done
          case "${words[$j]:-}" in
            push) for w in "${words[@]:$((j + 1))}"; do _ggs_push "$w"; done ;;
            config) for ((k = j + 1; k < n; k++)); do _ggs_cfg "${words[$k]}" "${words[$((k + 1))]:-}"; done ;;
          esac ;;
        gh)
          j="$(_ggs_skip_flags $((i + 1)))"
          case "${words[$j]:-}" in
            pr) k="$(_ggs_skip_flags $((j + 1)))" # gh accepts -R after pr too
              [[ "${words[$k]:-}" == merge ]] && echo gh-pr-merge ;;
            alias) [[ "${words[$((j + 1))]:-}" =~ ^(set|import)$ ]] && echo "gh-alias ${words[$((j + 1))]}" ;;
            api)
              # The whole command: a GraphQL query's ( splits the mutation name into another segment.
              [[ "$cmd" == *mergepullrequest* || "$cmd" == *enablepullrequestautomerge* ]] && echo "gh-api-merge mutation"
              for w in "${words[@]:$j}"; do
                case "$w" in */merge | */merge\?* | */merges | */merges\?*) echo "gh-api-merge $w" ;; esac
              done
              if [[ "${words[$((j + 1))]:-}" == graphql ]]; then
                for w in "${words[@]:$j}"; do case "$w" in --input* | *=@* | @*) echo "gh-api-file $w" ;; esac; done
              fi ;;
          esac ;;
      esac
    done
  done < <(printf '%s\n' "$cmd" | tr -d "\"'\\\\\$}{," | tr ';&|()`' '[\n*]')
  return 0
}
