#!/usr/bin/env bash
# Shared decoder for PreToolUse gates. Source it; do not execute.
#   tool_paths "$json"  fills TOOL_PATHS (array, one entry per target path) and returns:
#     0  paths found
#     2  object tool_input without a path (caller decides; see tool_paths_gate)
#     1  rejected; TOOL_PATHS_ERR holds the reason (caller must deny)
# Object input: first non-empty of .file_path, .notebook_path, .path. String input: apply_patch text; every Add/Update/
# Delete target and both ends of a Move are collected.

# bash 3.2 ${var#pat} / ${var%pat} are quadratic, so a path over PATH_MAX is denied before any
# expansion runs on it; otherwise a long path could outlast the hook timeout (timeout = allow).
_tp_max_path=1024
# The issue said "about 1 MB", but its goal is never timing out (timeout = allow): 250 headers with
# 4 KB paths in 1 MB took 4.5-8.5 s. 64 KB with 1 KB paths keeps the worst case far below 10 s.
_tp_max_input=65536
_tp_max_targets=1000
_tp_max_lines=5000 # lines left after collapsing body runs; ~50 us each in the loop
# Unicode whitespace a trimming parser would strip from a header path (bash 3.2 [[:space:]] misses
# these in the C locale, and NEL in every locale).
_tp_uspace=($'\xc2\x85' $'\xc2\xa0' $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83'
  $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a'
  $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' $'\xe3\x80\x80')

# Whitespace a trimming parser (Rust char::is_whitespace) skips before a header: space, tab, CR
# and the Unicode spaces. LF splits lines and VT/FF are denied as control characters.
_tp_ws=$' |\t|\r'
for _tp_w in "${_tp_uspace[@]}"; do _tp_ws+="|$_tp_w"; done
unset _tp_w

_tp_trimmed() {
  local w
  for w in "${_tp_uspace[@]}"; do [[ "$1" == *"$w"* ]] && return 1; done
  [[ "$1" == "${1#[[:space:]]}" && "$1" == "${1%[[:space:]]}" ]]
}

# Validate header path $1 (from line $2) and append it to TOOL_PATHS.
_tp_add() {
  [[ ${#1} -le $_tp_max_path ]] || { TOOL_PATHS_ERR="apply_patch path is too long (over $_tp_max_path characters)."; return 1; }
  _tp_trimmed "$1" || { TOOL_PATHS_ERR="apply_patch path has leading or trailing whitespace: '$2'."; return 1; }
  TOOL_PATHS+=("$1")
  [[ ${#TOOL_PATHS[@]} -le $_tp_max_targets ]] \
    || { TOOL_PATHS_ERR="apply_patch has too many file targets (over $_tp_max_targets); split the patch."; return 1; }
}

# shellcheck disable=SC2034 # TOOL_PATHS and TOOL_PATHS_ERR are read by the sourcing gate
tool_paths() {
  TOOL_PATHS=()
  TOOL_PATHS_ERR=""
  local kind patch line prev="" in_body=0 seen_end=0 p n=0
  # Indented header lookalike: a space, then only whitespace (tab, Unicode space), then a header.
  # A quoted header in code or docs ('*** End Patch') is ordinary content.
  local indented="^ ($_tp_ws)*\\*\\*\\* (Add File:|Update File:|Delete File:|Move to:|Begin Patch|End Patch|End of File)"

  # A slow parse could hit the hook timeout, and a timeout counts as allow.
  [[ $(printf '%s' "$1" | wc -c) -le $_tp_max_input ]] \
    || { TOOL_PATHS_ERR="hook input is too large (over $((_tp_max_input / 1024)) KB); split the patch."; return 1; }

  kind=$(printf '%s' "$1" | jq -r '.tool_input | type' 2>/dev/null) \
    || { TOOL_PATHS_ERR="tool_input unreadable: hook input is not valid JSON."; return 1; }

  case "$kind" in
    object)
      # First non-empty key wins (an empty file_path falls through); a non-string, NUL or multi-line
      # value is rejected, not coerced.
      p=$(printf '%s' "$1" | jq -r '[.tool_input | .file_path, .notebook_path, .path | select(. != null and . != "")]
        | if length == 0 then "" else .[0] end
        | if type == "string" and ((contains("\n") or contains("\u0000")) | not) then . else error("bad path") end' 2>/dev/null) \
        || { TOOL_PATHS_ERR="tool_input path must be a single-line string."; return 1; }
      [[ -z "$p" ]] && return 2
      [[ ${#p} -le $_tp_max_path ]] || { TOOL_PATHS_ERR="tool_input path is too long (over $_tp_max_path characters)."; return 1; }
      TOOL_PATHS=("$p")
      return 0 ;;
    string) ;;
    *) TOOL_PATHS_ERR="tool_input has unsupported type '$kind'; expected an object or an apply_patch string."; return 1 ;;
  esac

  # shortcut: a NUL inside a path cannot survive bash strings; jq escapes it, so reject it. Checked
  # before the collapse below, whose command substitution would warn about (and drop) the NUL.
  if printf '%s' "$1" | jq -e '.tool_input | contains("\u0000")' >/dev/null; then
    TOOL_PATHS_ERR="apply_patch input contains a NUL byte."; return 1
  fi
  # A parser that splits lines on VT, FF or FS..US would see headers this loop does not.
  if printf '%s' "$1" | jq -e '.tool_input | test("[\u0001-\u0008\u000b\u000c\u000e-\u001f]")' >/dev/null; then
    TOOL_PATHS_ERR="apply_patch input contains a control character (only tab, CR and LF are allowed)."; return 1
  fi

  # The bash loop costs ~50 us per line, so collapse each run of body lines (diff, hunk, context,
  # empty) to one '+' line in a single pass; indented header lookalikes stay for the loop to deny.
  # Empty lines count only once another line follows, so trailing newlines after End Patch are fine.
  patch=$(printf '%s' "$1" | jq -r '.tool_input' | TP_RE="$indented" LC_ALL=C awk '
    /^\r?$/ { e = 1; next }
    e { e = 0; if (!d) print "+"; d = 1 }
    /^[-+@ ]/ { if ($0 ~ ENVIRON["TP_RE"]) { print; d = 0 } else if (!d) { print "+"; d = 1 }; next }
    { d = 0; print }')

  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ $n -le $_tp_max_lines ]] || { TOOL_PATHS_ERR="apply_patch has too many lines after collapsing (limit $_tp_max_lines); split the patch."; return 1; }
    [[ "$line" =~ $'\r'$ ]] && line="${line:0:${#line}-1}" # not ${line%$'\r'}: quadratic on long lines
    if [[ $in_body -eq 0 ]]; then
      [[ "$line" == '*** Begin Patch' ]] || { TOOL_PATHS_ERR="apply_patch input must start with '*** Begin Patch'."; return 1; }
      in_body=1; prev="$line"; continue
    fi
    [[ $seen_end -eq 1 ]] && { TOOL_PATHS_ERR="apply_patch input has content after '*** End Patch'."; return 1; }
    # Shape check: anything but a header, hunk, diff or context line could be a header lookalike
    # (Unicode whitespace, tab) that a lenient parser trims into a real header.
    case "$line" in
      '' | [-+@*]* | ' '*) ;;
      *) TOOL_PATHS_ERR="apply_patch has an indented or non-patch line: '$line'."; return 1 ;;
    esac
    [[ "$line" =~ $indented ]] \
      && { TOOL_PATHS_ERR="apply_patch has an indented header line: '$line'."; return 1; }
    case "$line" in
      '***'*$'\r'*) TOOL_PATHS_ERR="apply_patch header contains a carriage return: '$line'."; return 1 ;;
      # guards the ${line#...} expansions below; 32 covers the longest header prefix
      '***'*) [[ ${#line} -le $((_tp_max_path + 32)) ]] || { TOOL_PATHS_ERR="apply_patch path is too long (over $_tp_max_path characters)."; return 1; } ;;
    esac
    case "$line" in
      '*** End Patch') seen_end=1 ;;
      '*** End of File') ;;
      '*** Add File: '* | '*** Delete File: '* | '*** Update File: '*)
        p="${line#'*** '*' File: '}" # shortest match strips "*** <Verb> File: " and keeps any " File: " inside the path
        [[ -z "$p" ]] && { TOOL_PATHS_ERR="apply_patch header has an empty path: '$line'."; return 1; }
        _tp_add "$p" "$line" || return 1 ;;
      '*** Move to: '*)
        p="${line#'*** Move to: '}"
        [[ "$prev" == '*** Update File: '* && -n "$p" ]] \
          || { TOOL_PATHS_ERR="apply_patch 'Move to' must directly follow an 'Update File' header and name a path."; return 1; }
        _tp_add "$p" "$line" || return 1 ;;
      '*'*) TOOL_PATHS_ERR="apply_patch has unsupported header: '$line'."; return 1 ;;
    esac
    prev="$line"
  done <<<"$patch"

  [[ $in_body -eq 1 && $seen_end -eq 1 ]] || { TOOL_PATHS_ERR="apply_patch input is truncated: missing '*** End Patch'."; return 1; }
  [[ ${#TOOL_PATHS[@]} -gt 0 ]] || { TOOL_PATHS_ERR="apply_patch input has no file headers (Add/Update/Delete)."; return 1; }
  return 0
}

# Run tool_paths on $1 for the gate named $2. Returns with TOOL_PATHS set when paths were
# found; otherwise exits the gate: deny on any error; for an object without a path, allow,
# or deny when $3 is "deny".
tool_paths_gate() {
  local rc=0
  tool_paths "$1" || rc=$?
  case $rc in
    0) return 0 ;;
    2) [[ "${3:-}" == deny ]] && tool_paths_deny "$2: tool_input has no file path (file_path, notebook_path or path)."
       exit 0 ;;
    *) tool_paths_deny "$2: $TOOL_PATHS_ERR"; exit 0 ;;
  esac
}

# Emit the standard PreToolUse deny JSON with the given reason.
tool_paths_deny() {
  # Truncated: the reason may quote a long line, and Linux caps one argument at 128 KB.
  jq -n --arg r "${1:0:1000}" '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":$r}}'
}
