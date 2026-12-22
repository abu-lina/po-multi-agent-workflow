#!/usr/bin/env bash
# Tests for #88: the lane Stop hook reports every turn, and a failed delivery shows as
# UNDELIVERED in `scripts/lane status`.
# Run directly: bash scripts/test-lane-signal-delivery.sh

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPTS/hooks/lane-signal-notify.sh"
LANE="$SCRIPTS/lane"
[[ -f "$HOOK" ]] || { echo "MISSING: $HOOK" >&2; exit 1; }

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null; then echo 1; else echo 0; fi; }
not() { ! "$@"; }

stub="$(mktemp -d)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"  # git worktree list prints the resolved /private path on macOS
trap 'rm -rf "$stub" "$tmp"' EXIT

# Stub rex: log every call; fail every call when REX_FAIL=1.
cat > "$stub/rex" <<'STUB'
#!/usr/bin/env bash
[[ "${REX_FAIL:-}" == 1 ]] && exit 1
printf '%s\n' "$*" >> "$REX_LOG"
STUB
# Stub gh: no PR for any branch.
printf '#!/usr/bin/env bash\nexit 1\n' > "$stub/gh"
chmod +x "$stub/rex" "$stub/gh"
export REX_LOG="$stub/rex.log"

BLOCKED='Lane #88: blocked: lane stopped without a valid signal, branch: fix/88-slug, last commit: init'
NO_SIGNAL='Lane #88: no signal yet (may be waiting on reviewers), branch: fix/88-slug, last commit: init'

# A main repo with one lane worktree, so both the hook and `lane status` see it.
new_lane() {
  repo="$tmp/$1"
  git init -q --initial-branch=main "$repo"
  git -C "$repo" commit -q --allow-empty -m init
  git -C "$repo" worktree add -q "$repo/.worktrees/88-slug" -b fix/88-slug
  lane="$repo/.worktrees/88-slug"
  printf 'ISSUE=88\nREX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$lane/.env.lane"
  : > "$REX_LOG"
}
stop() { (cd "$lane" && PATH="$stub:$PATH" bash "$HOOK" < /dev/null); }
count() { grep -cF -- "send -s ses1 -b blk1 $1" "$REX_LOG"; }
status_row() { (cd "$repo" && PATH="$stub:$PATH" bash "$LANE" status 2>/dev/null) | grep -F "$lane"; }
undelivered() { status_row | grep -q $'\tUNDELIVERED'; }

# AC1: a valid signal is delivered on every turn that writes one, not only the first
new_lane ac1
echo "blocked: need a secret" > "$lane/.lane-signal"
stop
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC1: first-turn blocked: signal reaches the foreman pane" "$(yes_if [ "$(count 'Lane #88: blocked: need a secret')" -eq 1 ])"
check "AC1: handoff: signal reaches the foreman pane on each later turn" "$(yes_if [ "$(count 'Lane #88: handoff: PR #9 ready for review')" -eq 2 ])"

# AC2: a turn with no signal sends "no signal yet", on every such turn, including after a handoff
new_lane ac2
stop
stop
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
stop
check "AC2: every no-signal turn sends no signal yet with branch and last commit" "$(yes_if [ "$(count "$NO_SIGNAL")" -eq 3 ])"
check "AC2: a no-signal turn never says blocked:" "$(yes_if not grep -q 'blocked:' "$REX_LOG")"

# AC3: a signal outside the vocabulary sends the blocked message, not silence
new_lane ac3
echo "done: all good" > "$lane/.lane-signal"
stop
check "AC3: off-vocabulary signal sends the blocked message with branch and last commit" "$(yes_if [ "$(count "$BLOCKED")" -eq 1 ])"
check "AC3: off-vocabulary text is not typed into the foreman pane" "$(yes_if not grep -q 'done: all good' "$REX_LOG")"

# AC4: rex send fails -> UNDELIVERED in lane status, .lane-signal not moved
new_lane ac4
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
REX_FAIL=1 stop
check "AC4: failed rex send keeps .lane-signal in place" "$(yes_if [ -f "$lane/.lane-signal" ])"
check "AC4: failed rex send does not create .lane-signal-sent" "$(yes_if [ ! -f "$lane/.lane-signal-sent" ])"
check "AC4: failed rex send shows UNDELIVERED in lane status" "$(yes_if undelivered)"
stop
check "AC4: next successful turn delivers the kept signal" "$(yes_if [ "$(count 'Lane #88: handoff: PR #9 ready for review')" -eq 1 ])"
check "AC4: next successful turn clears UNDELIVERED" "$(yes_if not undelivered)"

# AC5: .env.lane missing FOREMAN_BLOCK or REX_SESSION_ID -> UNDELIVERED in lane status
new_lane ac5a
printf 'ISSUE=88\nREX_SESSION_ID=ses1\n' > "$lane/.env.lane"
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC5: missing FOREMAN_BLOCK shows UNDELIVERED in lane status" "$(yes_if undelivered)"
check "AC5: missing FOREMAN_BLOCK keeps .lane-signal in place" "$(yes_if [ -f "$lane/.lane-signal" ])"
new_lane ac5b
printf 'ISSUE=88\nFOREMAN_BLOCK=blk1\n' > "$lane/.env.lane"
stop
check "AC5: missing REX_SESSION_ID shows UNDELIVERED in lane status" "$(yes_if undelivered)"

# Security: an agent-chosen long branch name can't push unbounded text into the foreman pane
new_lane cap
git -C "$lane" checkout -q -b "fix/$(printf 'x%.0s' {1..240})"
stop
msg="$(grep '^send -s ses1 -b blk1 ' "$REX_LOG")"
msg="${msg#send -s ses1 -b blk1 }"
check "cap: no-signal message with a 240-char branch is cut to 300 chars" "$(yes_if [ "${#msg}" -eq 300 ])"

# A lane that delivered fine is not marked UNDELIVERED
new_lane ok
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "delivered lane is not UNDELIVERED in lane status" "$(yes_if not undelivered)"
check "delivered lane still has a lane status row" "$(yes_if status_row)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
