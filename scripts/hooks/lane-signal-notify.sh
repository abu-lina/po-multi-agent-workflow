#!/usr/bin/env bash
# Stop hook: tell the foreman's Rex pane how every lane turn ended. A valid .lane-signal is
# sent as-is; a missing or off-vocabulary one becomes a blocked: message. If delivery fails,
# .lane-signal stays put and .lane-signal-undelivered marks the lane UNDELIVERED in
# `scripts/lane status`. Non-blocking: always exits 0.

cat > /dev/null  # consume stdin

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ "$root" == */.worktrees/* ]] || exit 0
[[ -f "$root/.env.lane" ]] || exit 0

undelivered() { printf '%s\n' "$1" > "$root/.lane-signal-undelivered" 2>/dev/null; exit 0; }

_get_env() { grep -m1 "^${1}=" "$2" 2>/dev/null | cut -d= -f2-; }
ISSUE="$(_get_env ISSUE "$root/.env.lane")"
REX_SESSION_ID="$(_get_env REX_SESSION_ID "$root/.env.lane")"
FOREMAN_BLOCK="$(_get_env FOREMAN_BLOCK "$root/.env.lane")"

[[ "$ISSUE" =~ ^[0-9]+$ ]] || undelivered "invalid ISSUE in .env.lane"
[[ "$REX_SESSION_ID" =~ ^[a-zA-Z0-9_:-]+$ ]] || undelivered "missing or invalid REX_SESSION_ID in .env.lane"
[[ "$FOREMAN_BLOCK" =~ ^[a-zA-Z0-9_:-]+$ ]] || undelivered "missing or invalid FOREMAN_BLOCK in .env.lane"

SIGNAL_VOCAB_RE='^(handoff|blocked): '

signal=""
[[ -f "$root/.lane-signal" ]] && signal="$(tr -dc '[:print:]' < "$root/.lane-signal")"
# Cap what an agent can type into the foreman pane.
signal="${signal:0:200}"

if [[ "$signal" =~ $SIGNAL_VOCAB_RE ]]; then
  msg="Lane #$ISSUE: $signal"
else
  branch="$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null | tr -dc '[:print:]')"
  last_commit="$(git -C "$root" log -1 --format='%s' 2>/dev/null | tr -dc '[:print:]')"
  msg="Lane #$ISSUE: blocked: lane stopped without a valid signal, branch: $branch, last commit: ${last_commit:0:100}"
fi

rex send -s "$REX_SESSION_ID" -b "$FOREMAN_BLOCK" "$msg" 2>/dev/null &&
  rex send-key -s "$REX_SESSION_ID" -b "$FOREMAN_BLOCK" enter 2>/dev/null ||
  undelivered "rex send failed: $msg"
rm -f "$root/.lane-signal-undelivered"

# On handoff, append a Final Summary section to .lane-notes.md for the foreman.
if [[ "$signal" == handoff:* && -f "$root/.lane-notes.md" ]]; then
  {
    printf '\n## Final Summary\n\n'
    printf -- '- **Outcome:** %s\n' "$signal"
  } >> "$root/.lane-notes.md" 2>/dev/null
fi

# Consume a delivered signal; if mv fails, rm it so the next Stop doesn't redeliver it.
[[ -f "$root/.lane-signal" ]] || exit 0
mv "$root/.lane-signal" "$root/.lane-signal-sent" 2>/dev/null ||
  { rm -f "$root/.lane-signal"; : > "$root/.lane-signal-sent"; } 2>/dev/null
exit 0
