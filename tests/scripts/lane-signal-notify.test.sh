#!/usr/bin/env bash
# Bash tests for scripts/hooks/lane-signal-notify.sh
# Run directly: bash tests/scripts/lane-signal-notify.test.sh

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/hooks/lane-signal-notify.sh"
[[ -f "$HOOK" ]] || { echo "MISSING: $HOOK" >&2; exit 1; }

PASS=0; FAIL=0

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { local label="$1" ok="$2"; [[ "$ok" == "1" ]] && pass "$label" || fail "$label"; }

# Build a fake rex (records args to rex.log) and a fake git (lets tests
# override show-toplevel via $MOCK_TOPLEVEL without recursion).
tmpbin="$(mktemp -d)"
REAL_GIT="$(command -v git)"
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

# ------------------------------------------------------------------

# Test 1: no-op when .env.lane absent
d1="$(mktemp -d)"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d1/.worktrees/99-slug" bash "$HOOK" <<< ""
check "no-op when .env.lane absent" "$([ ! -f "$rex_log" ] && echo 1 || echo 0)"
rm -rf "$d1"

# Test 2: fallback sent when .lane-signal absent (valid env, no prior signal file)
d2="$(mktemp -d)"; mkdir -p "$d2/.worktrees/42-slug"
(cd "$d2/.worktrees/42-slug" && "$REAL_GIT" init -q && "$REAL_GIT" commit --allow-empty -m "initial commit" -q)
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d2/.worktrees/42-slug/.env.lane"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d2/.worktrees/42-slug" bash "$HOOK" <<< ""
check "fallback sent when .lane-signal absent" "$([ -f "$rex_log" ] && echo 1 || echo 0)"
rm -rf "$d2"

# Test 3: signal consumed and file deleted
d3="$(mktemp -d)"; mkdir -p "$d3/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d3/.worktrees/42-slug/.env.lane"
printf 'handoff: finished feature X' > "$d3/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d3/.worktrees/42-slug" bash "$HOOK" <<< ""
got_rex="$(cat "$rex_log" 2>/dev/null || echo "")"
want_send="send -s ses1 -b blk1 Lane #42: handoff: finished feature X"
want_enter="send-key -s ses1 -b blk1 enter"
want_rex="$want_send
$want_enter"
check "rex send called with correct args" "$([ "$got_rex" = "$want_rex" ] && echo 1 || echo 0)"
check ".lane-signal deleted after delivery" "$([ ! -f "$d3/.worktrees/42-slug/.lane-signal" ] && echo 1 || echo 0)"
rm -rf "$d3"

# Test 4: no-op in main checkout (toplevel path has no .worktrees/)
d4="$(mktemp -d)"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d4/.env.lane"
printf 'blocked: waiting for schema' > "$d4/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d4" bash "$HOOK" <<< ""
rex_calls="$(cat "$rex_log" 2>/dev/null || echo "")"
check "no-op in main checkout: rex not called" "$([ -z "$rex_calls" ] && echo 1 || echo 0)"
check "no-op in main checkout: .lane-signal preserved" "$([ -f "$d4/.lane-signal" ] && echo 1 || echo 0)"
rm -rf "$d4"

# Test 5: rex send fails -> .lane-signal kept for the next turn, lane marked undelivered (#88)
cat > "$tmpbin/rex" <<ENDREX
#!/usr/bin/env bash
exit 1
ENDREX
chmod +x "$tmpbin/rex"
d5="$(mktemp -d)"; mkdir -p "$d5/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d5/.worktrees/42-slug/.env.lane"
printf 'handoff: done' > "$d5/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d5/.worktrees/42-slug" bash "$HOOK" <<< ""
check ".lane-signal kept when rex send fails" "$([ -f "$d5/.worktrees/42-slug/.lane-signal" ] && echo 1 || echo 0)"
check ".lane-signal-undelivered written when rex send fails" "$([ -f "$d5/.worktrees/42-slug/.lane-signal-undelivered" ] && echo 1 || echo 0)"
check "Enter not pressed when rex send fails" "$([ ! -f "$rex_log" ] && echo 1 || echo 0)"
rm -rf "$d5"
# Restore passing rex for any further tests
cat > "$tmpbin/rex" <<ENDREX
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$rex_log"
ENDREX
chmod +x "$tmpbin/rex"

# Test 7: send succeeds, send-key fails -> signal consumed (no second copy), lane marked undelivered (#88)
cat > "$tmpbin/rex" <<ENDREX
#!/usr/bin/env bash
if [[ "\${1:-}" == "send-key" ]]; then exit 1; fi
printf '%s\n' "\$*" >> "$rex_log"
ENDREX
chmod +x "$tmpbin/rex"
d7="$(mktemp -d)"; mkdir -p "$d7/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d7/.worktrees/42-slug/.env.lane"
printf 'handoff: done' > "$d7/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d7/.worktrees/42-slug" bash "$HOOK" <<< ""
check ".lane-signal consumed when send-key fails" "$([ ! -f "$d7/.worktrees/42-slug/.lane-signal" ] && echo 1 || echo 0)"
check ".lane-signal-undelivered written when send-key fails" "$([ -f "$d7/.worktrees/42-slug/.lane-signal-undelivered" ] && echo 1 || echo 0)"
rm -rf "$d7"
# Restore passing rex for any further tests
cat > "$tmpbin/rex" <<ENDREX
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$rex_log"
ENDREX
chmod +x "$tmpbin/rex"

# Test 6: no-op when FOREMAN_BLOCK fails validation (contains newline/spaces via embedded chars)
d6="$(mktemp -d)"; mkdir -p "$d6/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk with space\n' > "$d6/.worktrees/42-slug/.env.lane"
printf 'handoff: done' > "$d6/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d6/.worktrees/42-slug" bash "$HOOK" <<< ""
check "no-op when FOREMAN_BLOCK fails validation" "$([ ! -f "$rex_log" ] && echo 1 || echo 0)"
rm -rf "$d6"

# ------------------------------------------------------------------
# New tests for #16: vocabulary validation and fallback signal

# Test 8: invalid vocabulary -> blocked message instead of the text (#88)
d8="$(mktemp -d)"; mkdir -p "$d8/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d8/.worktrees/42-slug/.env.lane"
printf 'oops: some unexpected text' > "$d8/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d8/.worktrees/42-slug" bash "$HOOK" <<< ""
check "invalid vocabulary: blocked message sent" "$(grep -q 'Lane #42: blocked: lane stopped without a valid signal' "$rex_log" 2>/dev/null && echo 1 || echo 0)"
check "invalid vocabulary: text not typed into the pane" "$(! grep -q 'oops' "$rex_log" 2>/dev/null && echo 1 || echo 0)"
rm -rf "$d8"

# Test 9: injection attempt -> blocked message, the payload never reaches rex (#88)
d9="$(mktemp -d)"; mkdir -p "$d9/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d9/.worktrees/42-slug/.env.lane"
printf '$(rm -rf /)' > "$d9/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d9/.worktrees/42-slug" bash "$HOOK" <<< ""
check "injection attempt: blocked message sent" "$(grep -q 'Lane #42: blocked: lane stopped without a valid signal' "$rex_log" 2>/dev/null && echo 1 || echo 0)"
check "injection attempt: payload not typed into the pane" "$(! grep -qF 'rm -rf' "$rex_log" 2>/dev/null && echo 1 || echo 0)"
rm -rf "$d9"

# Test 10: fallback path — .lane-signal absent but valid .env.lane → send fallback
d10="$(mktemp -d)"; mkdir -p "$d10/.worktrees/42-slug"
# use real git for show-toplevel within the hook's fallback git log call
REAL_GIT_FOR_LOG="$REAL_GIT"
# Seed a git repo so git log works
(cd "$d10/.worktrees/42-slug" && "$REAL_GIT" init -q && "$REAL_GIT" commit --allow-empty -m "initial commit" -q)
branch_name="fix/42-slug"
(cd "$d10/.worktrees/42-slug" && "$REAL_GIT" checkout -b "$branch_name" -q)
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d10/.worktrees/42-slug/.env.lane"
# No .lane-signal
rm -f "$rex_log"
MOCK_TOPLEVEL="$d10/.worktrees/42-slug" bash "$HOOK" <<< ""
got_fallback="$(cat "$rex_log" 2>/dev/null || echo "")"
check "fallback: rex send called when .lane-signal absent" "$([ -n "$got_fallback" ] && echo 1 || echo 0)"
check "fallback: message contains Lane #42" "$(echo "$got_fallback" | grep -q 'Lane #42' && echo 1 || echo 0)"
check "fallback: message does not contain branch" "$(echo "$got_fallback" | grep -q "$branch_name" && echo 0 || echo 1)"
check "fallback: message contains 'no signal yet', not blocked:" "$(echo "$got_fallback" | grep -q 'no signal yet (may be waiting on reviewers)' && ! echo "$got_fallback" | grep -q 'blocked:' && echo 1 || echo 0)"
rm -rf "$d10"

# Test 11: fallback absent-signal with missing FOREMAN_BLOCK — silent exit, no rex call
d11="$(mktemp -d)"; mkdir -p "$d11/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\n' > "$d11/.worktrees/42-slug/.env.lane"  # FOREMAN_BLOCK missing
rm -f "$rex_log"
MOCK_TOPLEVEL="$d11/.worktrees/42-slug" bash "$HOOK" <<< ""
check "fallback with missing FOREMAN_BLOCK: rex not called" "$([ ! -f "$rex_log" ] && echo 1 || echo 0)"
rm -rf "$d11"

# Test 12: newline injection in signal — delivered text has no newline
d12="$(mktemp -d)"; mkdir -p "$d12/.worktrees/42-slug"
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d12/.worktrees/42-slug/.env.lane"
printf 'handoff: done\nrm -rf /' > "$d12/.worktrees/42-slug/.lane-signal"
rm -f "$rex_log"
MOCK_TOPLEVEL="$d12/.worktrees/42-slug" bash "$HOOK" <<< ""
delivered="$(cat "$rex_log" 2>/dev/null || echo "")"
check "signal newline injection: rex called" "$([ -f "$rex_log" ] && echo 1 || echo 0)"
check "signal newline injection: no newline in delivered text" "$([[ $(wc -l < "$rex_log") -eq 2 ]] && echo 1 || echo 0)"
rm -rf "$d12"

# Test 13: newline injection in fallback git commit subject — no newline in delivered message
d13="$(mktemp -d)"; mkdir -p "$d13/.worktrees/42-slug"
(cd "$d13/.worktrees/42-slug" && "$REAL_GIT" init -q && "$REAL_GIT" commit --allow-empty -m $'done\nrm -rf /' -q)
printf 'ISSUE=42\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$d13/.worktrees/42-slug/.env.lane"
# No .lane-signal
rm -f "$rex_log"
MOCK_TOPLEVEL="$d13/.worktrees/42-slug" bash "$HOOK" <<< ""
fallback_msg="$(cat "$rex_log" 2>/dev/null || echo "")"
check "fallback newline injection: rex called" "$([ -f "$rex_log" ] && echo 1 || echo 0)"
check "fallback newline injection: no newline in delivered message" "$([[ $(wc -l < "$rex_log") -eq 2 ]] && echo 1 || echo 0)"
rm -rf "$d13"

# ------------------------------------------------------------------

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
