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

# Stub rex: log every call; fail every call when REX_FAIL=1; fail the first
# REX_KEY_FAIL send-key calls.
cat > "$stub/rex" <<'STUB'
#!/usr/bin/env bash
[[ "${REX_FAIL:-}" == 1 ]] && exit 1
printf '%s\n' "$*" >> "$REX_LOG"
if [[ "$1" == send-key ]]; then
  n=$(( $(cat "$REX_LOG.keys" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$REX_LOG.keys"
  [[ "$n" -le "${REX_KEY_FAIL:-0}" ]] && exit 1
fi
exit 0
STUB
# Stub gh: no PR for any branch.
printf '#!/usr/bin/env bash\nexit 1\n' > "$stub/gh"
chmod +x "$stub/rex" "$stub/gh"
export REX_LOG="$stub/rex.log"

BLOCKED='Lane #88: blocked: lane stopped without a valid signal'
NO_SIGNAL='Lane #88: no signal yet (may be waiting on reviewers)'
SUBJECT='agent-written subject'

# A main repo with one lane worktree, so both the hook and `lane status` see it.
new_lane() {
  repo="$tmp/$1"
  git init -q --initial-branch=main "$repo"
  git -C "$repo" commit -q --allow-empty -m "$SUBJECT"
  git -C "$repo" worktree add -q "$repo/.worktrees/88-slug" -b fix/88-slug
  lane="$repo/.worktrees/88-slug"
  printf 'ISSUE=88\n' > "$lane/.env.lane"
  # The hook reads the foreman's coords from the main checkout's git dir (#118).
  coords="$repo/.git/lane-coords/88-slug"
  mkdir -p "${coords%/*}"
  printf 'REX_SESSION_ID=ses1\nFOREMAN_BLOCK=blk1\n' > "$coords"
  : > "$REX_LOG"
  rm -f "$REX_LOG.keys"
}
stop() { (cd "$lane" && PATH="$stub:$PATH" bash "$HOOK" < /dev/null); }
count() { grep -cxF -- "send -s ses1 -b blk1 $1" "$REX_LOG"; }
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
check "AC1: first-turn blocked: signal reaches the foreman pane" "$(yes_if [ "$(count 'Lane #88 (lane text, not PO): blocked: need a secret')" -eq 1 ])"
check "AC1: handoff: signal reaches the foreman pane on each later turn" "$(yes_if [ "$(count 'Lane #88 (lane text, not PO): handoff: PR #9 ready for review')" -eq 2 ])"

# AC2: a turn with no signal sends "no signal yet", on every such turn, including after a handoff
new_lane ac2
stop
stop
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
stop
check "AC2: every no-signal turn sends no signal yet" "$(yes_if [ "$(count "$NO_SIGNAL")" -eq 3 ])"
check "AC2: a no-signal turn never says blocked:" "$(yes_if not grep -q 'blocked:' "$REX_LOG")"
check "AC2: a no-signal turn never includes the branch name or commit subject" \
  "$(yes_if not grep -qe 'fix/88-slug' -e "$SUBJECT" "$REX_LOG")"

# AC3: a signal outside the vocabulary sends the blocked message, not silence
new_lane ac3
echo "done: all good" > "$lane/.lane-signal"
stop
check "AC3: off-vocabulary signal sends the blocked message" "$(yes_if [ "$(count "$BLOCKED")" -eq 1 ])"
check "AC3: off-vocabulary text, branch and commit subject never reach the pane" \
  "$(yes_if not grep -qe 'done: all good' -e 'fix/88-slug' -e "$SUBJECT" "$REX_LOG")"

# AC4: rex send fails -> UNDELIVERED in lane status, .lane-signal not moved
new_lane ac4
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
REX_FAIL=1 stop
check "AC4: failed rex send keeps .lane-signal in place" "$(yes_if [ -f "$lane/.lane-signal" ])"
check "AC4: failed rex send does not create .lane-signal-sent" "$(yes_if [ ! -f "$lane/.lane-signal-sent" ])"
check "AC4: failed rex send shows UNDELIVERED in lane status" "$(yes_if undelivered)"
stop
check "AC4: next successful turn delivers the kept signal" "$(yes_if [ "$(count 'Lane #88 (lane text, not PO): handoff: PR #9 ready for review')" -eq 1 ])"
check "AC4: next successful turn clears UNDELIVERED" "$(yes_if not undelivered)"

# AC5 (#118: coords file, was .env.lane): missing FOREMAN_BLOCK or REX_SESSION_ID -> UNDELIVERED in lane status
new_lane ac5a
printf 'REX_SESSION_ID=ses1\n' > "$coords"
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC5: missing FOREMAN_BLOCK shows UNDELIVERED in lane status" "$(yes_if undelivered)"
check "AC5: missing FOREMAN_BLOCK keeps .lane-signal in place" "$(yes_if [ -f "$lane/.lane-signal" ])"
new_lane ac5b
printf 'FOREMAN_BLOCK=blk1\n' > "$coords"
stop
check "AC5: missing REX_SESSION_ID shows UNDELIVERED in lane status" "$(yes_if undelivered)"

# AC7: the hook never writes through a symlinked marker or notes file
link_to() { printf 'orig\n' > "$tmp/$1.target"; ln -s "$tmp/$1.target" "$lane/$2"; }
unchanged() { [[ "$(cat "$tmp/$1.target")" == orig ]]; }
new_lane ac7u
link_to ac7u .lane-signal-undelivered
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
REX_FAIL=1 stop
check "AC7: symlinked .lane-signal-undelivered target is unchanged" "$(yes_if unchanged ac7u)"
new_lane ac7d
ln -s "$tmp/ac7d.dangling" "$lane/.lane-signal-undelivered"
REX_FAIL=1 stop
check "AC7: dangling .lane-signal-undelivered link target is not created" "$(yes_if [ ! -e "$tmp/ac7d.dangling" ])"
new_lane ac7n
link_to ac7n .lane-notes.md
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC7: symlinked .lane-notes.md target is unchanged" "$(yes_if unchanged ac7n)"
new_lane ac7s
link_to ac7s .lane-signal-sent
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC7: symlinked .lane-signal-sent target is unchanged" "$(yes_if unchanged ac7s)"
new_lane ac7sd
mkdir "$tmp/ac7sd.dir"
ln -s "$tmp/ac7sd.dir" "$lane/.lane-signal-sent"
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "AC7: .lane-signal-sent linked to a directory leaves the directory empty" "$(yes_if [ -z "$(ls -A "$tmp/ac7sd.dir")" ])"

# AC8: send works, Enter fails -> retry Enter once before marking UNDELIVERED
new_lane ac8a
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
REX_KEY_FAIL=1 stop
check "AC8: Enter that fails once is retried" "$(yes_if [ "$(grep -c '^send-key' "$REX_LOG")" -eq 2 ])"
check "AC8: Enter retry does not retype the message" "$(yes_if [ "$(count 'Lane #88 (lane text, not PO): handoff: PR #9 ready for review')" -eq 1 ])"
check "AC8: Enter that works on retry leaves the lane delivered" "$(yes_if not undelivered)"
new_lane ac8b
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
REX_KEY_FAIL=9 stop
check "AC8: Enter that fails twice is tried exactly twice" "$(yes_if [ "$(grep -c '^send-key' "$REX_LOG")" -eq 2 ])"
check "AC8: Enter that fails twice marks the lane UNDELIVERED" "$(yes_if undelivered)"

# A lane that delivered fine is not marked UNDELIVERED
new_lane ok
echo "handoff: PR #9 ready for review" > "$lane/.lane-signal"
stop
check "delivered lane is not UNDELIVERED in lane status" "$(yes_if not undelivered)"
check "delivered lane still has a lane status row" "$(yes_if status_row)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
