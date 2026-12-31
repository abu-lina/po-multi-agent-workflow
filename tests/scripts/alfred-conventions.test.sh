#!/usr/bin/env bash
# Tests for #42: Alfred conventions (.lane-notes.md, .review-results/, stop hook, brief)
# Run directly: bash tests/scripts/alfred-conventions.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/scripts/hooks/lane-signal-notify.sh"
LANE_SH="$ROOT/scripts/lane.sh"
GITIGNORE="$ROOT/.gitignore"

[[ -f "$HOOK" ]] || { echo "MISSING: $HOOK" >&2; exit 1; }
[[ -f "$LANE_SH" ]] || { echo "MISSING: $LANE_SH" >&2; exit 1; }

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { local label="$1" ok="$2"; [[ "$ok" == "1" ]] && pass "$label" || fail "$label"; }

REAL_GIT="$(command -v git)"

# ------------------------------------------------------------------
# .gitignore: .lane-notes.md and .review-results/ are ignored

check ".gitignore contains .lane-notes.md" \
  "$(grep -qx '.lane-notes.md' "$GITIGNORE" && echo 1 || echo 0)"

check ".gitignore contains .review-results/" \
  "$(grep -qx '.review-results/' "$GITIGNORE" && echo 1 || echo 0)"

# ------------------------------------------------------------------
# Stop hook: appends Final Summary to .lane-notes.md on handoff

tmpbin="$(mktemp -d)"
rex_log="$tmpbin/rex.log"

cat > "$tmpbin/rex" <<ENDREX
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$rex_log"
ENDREX
chmod +x "$tmpbin/rex"

cat > "$tmpbin/git" <<ENDGIT
#!/usr/bin/env bash
if [[ "\${1:-}" == "rev-parse" && "\${2:-}" == "--show-toplevel" ]]; then
  printf '%s\n' "\${MOCK_TOPLEVEL:-}"; exit 0
fi
exec "$REAL_GIT" "\$@"
ENDGIT
chmod +x "$tmpbin/git"
trap 'rm -rf "$tmpbin"' EXIT
export PATH="$tmpbin:$PATH"

# .env.lane plus the foreman coords the hook reads from the main checkout's git dir (#118).
lane_env() {
  printf 'ISSUE=42\n' > "$1/.worktrees/42-slug/.env.lane"
  "$REAL_GIT" init -q "$1"; mkdir -p "$1/.git/lane-coords"
  printf '%b' "$2" > "$1/.git/lane-coords/42-slug"
}


# Test: handoff signal appends Final Summary section to .lane-notes.md
d1="$(mktemp -d)"; mkdir -p "$d1/.worktrees/42-slug"
lane_env "$d1" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf 'handoff: PR #99 ready for review' > "$d1/.worktrees/42-slug/.lane-signal"
printf '# Lane Notes\n\nSome existing content\n' > "$d1/.worktrees/42-slug/.lane-notes.md"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d1/.worktrees/42-slug" bash "$HOOK" <<< ""
check "handoff appends Final Summary to .lane-notes.md" \
  "$(grep -q '## Final Summary' "$d1/.worktrees/42-slug/.lane-notes.md" && echo 1 || echo 0)"
check "Final Summary contains outcome" \
  "$(grep -q 'handoff' "$d1/.worktrees/42-slug/.lane-notes.md" && echo 1 || echo 0)"
rm -rf "$d1"

# Test: handoff creates .lane-notes.md if it doesn't exist
d2="$(mktemp -d)"; mkdir -p "$d2/.worktrees/42-slug"
lane_env "$d2" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf 'handoff: PR #100 ready for review' > "$d2/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d2/.worktrees/42-slug" bash "$HOOK" <<< ""
check "handoff skips Final Summary when .lane-notes.md absent" \
  "$([ ! -f "$d2/.worktrees/42-slug/.lane-notes.md" ] && echo 1 || echo 0)"
rm -rf "$d2"

# Test: blocked signal does NOT append Final Summary
d3="$(mktemp -d)"; mkdir -p "$d3/.worktrees/42-slug"
lane_env "$d3" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf 'blocked: waiting for schema' > "$d3/.worktrees/42-slug/.lane-signal"
printf '# Lane Notes\n' > "$d3/.worktrees/42-slug/.lane-notes.md"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d3/.worktrees/42-slug" bash "$HOOK" <<< ""
check "blocked signal does not append Final Summary" \
  "$(grep -q '## Final Summary' "$d3/.worktrees/42-slug/.lane-notes.md" && echo 0 || echo 1)"
rm -rf "$d3"

# ------------------------------------------------------------------
# #160: structured blockers. Only the first line reaches the foreman; .lane-signal-sent keeps every line.

structured=$'blocked: Use execFile or spawn for rex send?\nrecommendation: execFile, simpler and no shell\noption: spawn with a stream\noption: keep the old exec call\n'
d4="$(mktemp -d)"; mkdir -p "$d4/.worktrees/42-slug"
lane_env "$d4" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf '%s' "$structured" > "$d4/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d4/.worktrees/42-slug" bash "$HOOK" <<< ""
check "structured blocker reaches the foreman as just its first line" \
  "$(grep -qxF 'send -s ses1 -b blk1 Lane #42 (lane text, not PO): blocked: Use execFile or spawn for rex send?' "$rex_log" && echo 1 || echo 0)"
check "structured blocker: .lane-signal-sent keeps all lines" \
  "$([[ "$(cat "$d4/.worktrees/42-slug/.lane-signal-sent"; echo x)" == "${structured}x" ]] && echo 1 || echo 0)"
rm -rf "$d4"

# Old single-line signals behave exactly as before: same message, same consumed file.
for old in 'blocked: waiting for schema' $'blocked: waiting for schema\n'; do
  d5="$(mktemp -d)"; mkdir -p "$d5/.worktrees/42-slug"
  lane_env "$d5" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
  printf '%s' "$old" > "$d5/.worktrees/42-slug/.lane-signal"
  rm -f "$rex_log"
  MOCK_TOPLEVEL="$d5/.worktrees/42-slug" bash "$HOOK" <<< ""
  check "old single-line blocker delivered unchanged ($(printf '%q' "$old"))" \
    "$([[ "$(cat "$rex_log")" == $'send -s ses1 -b blk1 Lane #42 (lane text, not PO): blocked: waiting for schema\nsend-key -s ses1 -b blk1 enter' ]] && echo 1 || echo 0)"
  check "old single-line blocker consumed into .lane-signal-sent ($(printf '%q' "$old"))" \
    "$([[ ! -e "$d5/.worktrees/42-slug/.lane-signal" && "$(cat "$d5/.worktrees/42-slug/.lane-signal-sent"; echo x)" == "${old}x" ]] && echo 1 || echo 0)"
  rm -rf "$d5"
done

# A first line outside the vocabulary is invalid even if a later line is valid.
d6="$(mktemp -d)"; mkdir -p "$d6/.worktrees/42-slug"
lane_env "$d6" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf 'recommendation: x\nblocked: y\n' > "$d6/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d6/.worktrees/42-slug" bash "$HOOK" <<< ""
check "only the first line is validated" \
  "$(grep -qF 'Lane #42: blocked: lane stopped without a valid signal' "$rex_log" && echo 1 || echo 0)"
rm -rf "$d6"

# Handoff Final Summary uses only the first line.
d7="$(mktemp -d)"; mkdir -p "$d7/.worktrees/42-slug"
lane_env "$d7" 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n'
printf 'handoff: PR #9 ready\noption: ignored\n' > "$d7/.worktrees/42-slug/.lane-signal"
printf '# Lane Notes\n' > "$d7/.worktrees/42-slug/.lane-notes.md"
MOCK_TOPLEVEL="$d7/.worktrees/42-slug" bash "$HOOK" <<< ""
check "handoff Final Summary has only the first line" \
  "$(grep -qxF -- '- **Outcome:** handoff: PR #9 ready' "$d7/.worktrees/42-slug/.lane-notes.md" && echo 1 || echo 0)"
rm -rf "$d7"

# ------------------------------------------------------------------
# #160 docs: lane.md documents the format, Plan checkboxes and the .lane-signal-sent rename

LANE_DOC_160="$ROOT/docs/agents/lane.md"
for line in 'blocked: Use execFile or spawn for rex send?' 'recommendation: execFile, simpler and no shell' \
  'option: spawn with a stream' 'option: keep the old exec call'; do
  check "lane.md has blocker example line: $line" "$(grep -qxF "$line" "$LANE_DOC_160" && echo 1 || echo 0)"
done
check "lane.md states the Plan is a checkbox list" \
  "$(grep -q 'Plan.*- \[ \]' "$LANE_DOC_160" && echo 1 || echo 0)"
check "lane.md documents the .lane-signal-sent rename for readers" \
  "$(grep -q 'newest of `.lane-signal` and `.lane-signal-sent`' "$LANE_DOC_160" && echo 1 || echo 0)"

check "GLOSSARY.md defines Structured Blocker" \
  "$(grep -qi '^\*\*Structured Blocker\*\*:' "$ROOT/GLOSSARY.md" && echo 1 || echo 0)"
check "GLOSSARY.md defines Old-Style Blocker" \
  "$(grep -qi '^\*\*Old-Style Blocker\*\*:' "$ROOT/GLOSSARY.md" && echo 1 || echo 0)"

# ------------------------------------------------------------------
# Lane brief template: includes .lane-notes.md instructions

brief="$(bash -c 'source "$1"; _lane_prompt 42' _ "$LANE_SH")"

check "brief mentions .lane-notes.md" \
  "$(echo "$brief" | grep -q '.lane-notes.md' && echo 1 || echo 0)"

check "brief mentions maintaining lane notes" \
  "$(echo "$brief" | grep -qi 'lane.notes\|lane-notes' && echo 1 || echo 0)"

# ------------------------------------------------------------------
# Foreman doc references .review-results/
FOREMAN_DOC="$ROOT/docs/agents/foreman.md"
check "foreman.md Stage 5 references .review-results/" \
  "$(grep -q '\.review-results/' "$FOREMAN_DOC" && echo 1 || echo 0)"

# Lane doc references .lane-notes.md
LANE_DOC="$ROOT/docs/agents/lane.md"
check "lane.md references .lane-notes.md maintenance" \
  "$(grep -q '\.lane-notes\.md' "$LANE_DOC" && echo 1 || echo 0)"

# ------------------------------------------------------------------

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
