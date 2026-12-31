#!/usr/bin/env bash
# Stop hook: tell the foreman's Rex pane how every lane turn ended. A valid .lane-signal is
# sent by its first line only; a missing one becomes "no signal yet", an off-vocabulary one a blocked: message. If delivery fails,
# .lane-signal stays put and .lane-signal-undelivered marks the lane UNDELIVERED in
# `scripts/lane status`. Non-blocking: always exits 0.

cat > /dev/null  # consume stdin

root="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ "$root" == */.worktrees/* ]] || exit 0
[[ -f "$root/.env.lane" ]] || exit 0

# rm the old file, then noclobber (O_EXCL) so a symlink planted in its place is never written through.
mark_undelivered() { { rm -f "$root/.lane-signal-undelivered"; (set -C; printf '%s\n' "$1" > "$root/.lane-signal-undelivered"); } 2>/dev/null; }

_get_env() { grep -m1 "^${1}=" "$2" 2>/dev/null | cut -d= -f2-; }
# From the worktree name, not .env.lane, so a lane can't report as another lane (#118).
ISSUE="${root##*/}"; ISSUE="${ISSUE%%-*}"
[[ "$ISSUE" =~ ^[0-9]+$ ]] || { mark_undelivered "worktree name ${root##*/} has no issue number"; exit 0; }
# The foreman's pane comes from the main checkout's git dir, written by scripts/lane (#118):
# the agent can edit .env.lane and would point its signals at another pane.
coords="$(git -C "${root%/.worktrees/*}" rev-parse --absolute-git-dir 2>/dev/null)/lane-coords/${root##*/}"
legacy=""
if [[ ! -e "$coords" && ! -L "$coords" && ! -L "${coords%/*}" ]]; then
  # Lane started by a lane.sh older than #118: no coords file yet, so use .env.lane until it restarts.
  coords="$root/.env.lane"; legacy=" (legacy coords, restart this lane)"
fi
[[ -f "$coords" && ! -L "$coords" && ! -L "${coords%/*}" ]] ||
  { mark_undelivered "missing or symlinked coords file $coords; rerun scripts/lane $ISSUE"; exit 0; }
REX_SESSION_ID="$(_get_env REX_SESSION_ID "$coords")"
FOREMAN_BLOCK="$(_get_env FOREMAN_BLOCK "$coords")"

[[ "$REX_SESSION_ID" =~ ^[a-zA-Z0-9_:-]+$ ]] || { mark_undelivered "missing or invalid REX_SESSION_ID in $coords"; exit 0; }
[[ "$FOREMAN_BLOCK" =~ ^[a-zA-Z0-9_:-]+$ ]] || { mark_undelivered "missing or invalid FOREMAN_BLOCK in $coords"; exit 0; }

SIGNAL_VOCAB_RE='^(handoff|blocked): '

signal=""
# First line only: later recommendation:/option: lines are for Alfred, not the foreman (#160).
# Squeeze spaces: padding could wrap a fake unmarked "Lane #N:" onto its own pane line.
[[ -f "$root/.lane-signal" ]] && signal="$(head -n 1 "$root/.lane-signal" | tr -dc '[:print:]' | tr -s ' ')"
# Cap what an agent can type into the foreman pane.
signal="${signal:0:200}"

# Only a valid signal carries agent-written text, marked so the foreman never reads it as the PO.
if [[ "$signal" =~ $SIGNAL_VOCAB_RE ]]; then
  msg="Lane #$ISSUE$legacy (lane text, not PO): $signal"
elif [[ -f "$root/.lane-signal" ]]; then
  msg="Lane #$ISSUE$legacy: blocked: lane stopped without a valid signal"
elif [[ -n "${LANE_RUNNER:-}" ]]; then
  # A background lane's runner reports the exit itself; one message, not two.
  exit 0
else
  msg="Lane #$ISSUE$legacy: no signal yet (may be waiting on reviewers)"
fi

# On a failed send, keep .lane-signal so the next turn retries it.
rex send -s "$REX_SESSION_ID" -b "$FOREMAN_BLOCK" "$msg" 2>/dev/null ||
  { mark_undelivered "rex send failed: $msg"; exit 0; }
# The text is in the pane now: retry only Enter, once. A failed Enter still consumes the signal so the next turn doesn't retype it.
if rex send-key -s "$REX_SESSION_ID" -b "$FOREMAN_BLOCK" enter 2>/dev/null ||
  rex send-key -s "$REX_SESSION_ID" -b "$FOREMAN_BLOCK" enter 2>/dev/null; then
  rm -f "$root/.lane-signal-undelivered"
else
  mark_undelivered "rex send-key failed, typed but not submitted: $msg"
fi

# On handoff, append a Final Summary section to .lane-notes.md for the foreman.
if [[ "$signal" == handoff:* && -f "$root/.lane-notes.md" && ! -L "$root/.lane-notes.md" ]]; then
  {
    printf '\n## Final Summary\n\n'
    printf -- '- **Outcome:** %s\n' "$signal"
  } >> "$root/.lane-notes.md" 2>/dev/null
fi

# Consume a delivered signal; if mv fails, rm it so the next Stop doesn't redeliver it.
# rm first: mv onto a symlink to a directory would move the signal into that directory.
[[ -f "$root/.lane-signal" ]] || exit 0
rm -f "$root/.lane-signal-sent"
mv "$root/.lane-signal" "$root/.lane-signal-sent" 2>/dev/null ||
  { rm -f "$root/.lane-signal"; (set -C; : > "$root/.lane-signal-sent"); } 2>/dev/null
exit 0
