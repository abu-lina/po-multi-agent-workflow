#!/usr/bin/env bash
# Tests for #89: background lanes run `claude -p` without a Rex pane.
# Run directly: bash scripts/test-lane-background.sh
# shellcheck disable=SC2016 # bash -c bodies expand their own $1/$2

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LANE="$SCRIPTS/lane"

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null 2>&1; then echo 1; else echo 0; fi; }
not() { ! "$@"; }

T="$(cd "$(mktemp -d)" && pwd -P)"  # git worktree list prints the resolved /private path on macOS
bin="$T/bin"; mock="$T/mock"; repo="$T/repo"; origin="$T/origin.git"
mkdir -p "$bin" "$mock"
cleanup() {
  # Kill any runner a failed test left behind.
  local f pid
  for f in "$repo"/.worktrees/*/.env.lane; do
    pid="$(grep '^LANE_PID=' "$f" 2>/dev/null | tail -1 | cut -d= -f2-)"
    [[ "$pid" =~ ^[0-9]+$ ]] && { pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null; }
  done
  rm -rf "$T"
}
trap cleanup EXIT

git init -q --bare --initial-branch=main "$origin"
git clone -q "$origin" "$repo" 2>/dev/null
git -C "$repo" checkout -q -b main 2>/dev/null
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$repo" push -q -u origin main
for b in feat/101-alpha feat/102-beta feat/103-gamma feat/104-delta; do git -C "$repo" push -q origin "main:refs/heads/$b"; done

export REX_SESSION=ses1 REX_BLOCK=blk1 MOCK_DIR="$mock" REX_LOG="$mock/rex.log" GH_LOG="$mock/gh.log"
: > "$REX_LOG"; : > "$GH_LOG"; echo 0 > "$mock/claude.calls"

cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
[[ -f "$MOCK_DIR/rexfail" ]] && exit 1
printf '%s\n' "$*" >> "$REX_LOG"
case "$1" in
  split) printf '{"block_ids":["blk9"]}\n' ;;
  capture) printf '─────\n❯ \n' ;;
esac
exit 0
STUB
# gh: issue view applies the caller's --jq to $MOCK_DIR/labels-<issue>.json; pr view says MERGED.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  "issue view")
    f="$MOCK_DIR/labels-$3.json"; [[ -f "$f" ]] || f="$MOCK_DIR/labels-default.json"
    prev=""; q="."
    for a in "$@"; do [[ "$prev" == --jq ]] && q="$a"; prev="$a"; done
    jq -r "$q" "$f" ;;
  "pr view") echo MERGED ;;
esac
exit 0
STUB
# claude: records argv per call; behaviour comes from files in $MOCK_DIR:
#   sleep (seconds), signal (written to .lane-signal, then the Stop hook runs, like real claude),
#   denied (adds a permission denial to the result line), rc (exit code).
{ printf '#!/usr/bin/env bash\nHOOK=%q\n' "$SCRIPTS/hooks/lane-signal-notify.sh"
cat <<'STUB'
n=$(( $(cat "$MOCK_DIR/claude.calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$MOCK_DIR/claude.calls"
printf '%s\n' "$@" > "$MOCK_DIR/claude.argv.$n"
echo '{"type":"system","subtype":"init"}'
# Background sleep: a grandchild of the runner, like a dev server claude starts.
if [[ -f "$MOCK_DIR/sleep" ]]; then sleep "$(cat "$MOCK_DIR/sleep")" & echo $! > "$MOCK_DIR/sleep.pid"; wait; fi
denials='[]'
[[ -f "$MOCK_DIR/denied" ]] && denials='[{"tool_name":"Bash","tool_use_id":"t1","tool_input":{"command":"curl x"}}]'
printf '{"type":"result","subtype":"success","permission_denials":%s}\n' "$denials"
[[ -f "$MOCK_DIR/signal" ]] && cat "$MOCK_DIR/signal" > .lane-signal
bash "$HOOK" < /dev/null
exit "$(cat "$MOCK_DIR/rc" 2>/dev/null || echo 0)"
STUB
} > "$bin/claude"
chmod +x "$bin/rex" "$bin/gh" "$bin/claude"
echo '{"labels":[{"name":"type:feature"},{"name":"area:infra"}]}' > "$mock/labels-default.json"
echo '{"labels":[{"name":"type:feature"},{"name":"area:ui"}]}' > "$mock/labels-103.json"

lane() { (cd "$repo" && PATH="$bin:$PATH" bash "$LANE" "$@" 2>&1); }
wt() { echo "$repo/.worktrees/$1"; }
env_get() { grep "^$2=" "$(wt "$1")/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-; }
running() { [[ "$1" =~ ^[0-9]+$ ]] && kill -0 "$1" 2>/dev/null; }
# Wait (5 s max) for the lane's runner to exit.
wait_bg() { local pid i=0; pid="$(env_get "$1" LANE_PID)"; while running "$pid" && (( i < 50 )); do sleep 0.1; i=$((i + 1)); done; }
last_argv() { cat "$mock/claude.argv.$(cat "$mock/claude.calls")"; }
sent() { grep -qxF -- "send -s ${2:-ses1} -b ${3:-blk1} $1" "$REX_LOG"; }
splits() { grep -c '^split ' "$REX_LOG"; }
mock_reset() { rm -f "$mock/sleep" "$mock/sleep.pid" "$mock/signal" "$mock/denied" "$mock/rc" "$mock/rexfail"; : > "$REX_LOG"; }
# Wait (5 s max) for the stub's sleep to start, then print its PID.
sleep_pid() { local i=0; while [[ ! -s "$mock/sleep.pid" ]] && (( i < 50 )); do sleep 0.1; i=$((i + 1)); done; cat "$mock/sleep.pid"; }
row() { lane status | grep -F "$(wt "$1")"$'\t'; }

# AC1: --background starts with no pane, a log, a saved session id and mode in status
mock_reset
out="$(lane start 101 alpha --background)"; rc=$?
wait_bg 101-alpha
sid="$(env_get 101-alpha LANE_SESSION_ID)"
check "AC1: start --background exits 0" "$(yes_if [ "$rc" -eq 0 ])"
check "AC1: start --background opens no Rex pane" "$(yes_if [ "$(splits)" -eq 0 ])"
check "AC1: start --background writes .lane.log" "$(yes_if [ -s "$(wt 101-alpha)/.lane.log" ])"
check "AC1: start --background saves a session id" "$(yes_if grep -qE '^[0-9A-Fa-f-]{36}$' <<< "$sid")"
check "AC1: claude runs headless with that session id" \
  "$(yes_if bash -c 'grep -qx -- -p <<< "$1" && grep -qx -- --session-id <<< "$1" && grep -qxF -- "$2" <<< "$1"' _ "$(last_argv)" "$sid")"
check "AC1: claude runs without --dangerously-skip-permissions" "$(yes_if not grep -q dangerously <<< "$(last_argv)")"
# A user-level defaultMode of bypassPermissions would otherwise skip the project allowlist.
check "AC1: claude runs with --permission-mode default" "$(yes_if grep -qxF -- default <<< "$(last_argv | grep -xA1 -- --permission-mode)")"
check "AC1: scripts/lane status shows mode background" "$(yes_if grep -q $'\tbackground' <<< "$(row 101-alpha)")"

# AC2: without the flag, the pane behaviour is unchanged
mock_reset
calls_before="$(cat "$mock/claude.calls")"
out="$(lane start 102 beta)"; rc=$?
check "AC2: start without the flag exits 0" "$(yes_if [ "$rc" -eq 0 ])"
check "AC2: start without the flag opens one Rex pane" "$(yes_if [ "$(splits)" -eq 1 ])"
check "AC2: start without the flag sends the brief to the pane" "$(yes_if grep -q 'brief sent to block blk9' <<< "$out")"
check "AC2: start without the flag runs no headless claude" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
check "AC2: start without the flag records the pane, no background mode" \
  "$(yes_if bash -c '[[ "$1" == blk9 && -z "$2" ]]' _ "$(env_get 102-beta LANE_BLOCK)" "$(env_get 102-beta LANE_MODE)")"
check "AC2: scripts/lane status shows mode pane" "$(yes_if grep -q $'\tpane' <<< "$(row 102-beta)")"

# AC3: a background lane for a UI issue warns about the missing dev-server pane and ui-taste gate
mock_reset
out="$(lane start 103 gamma --background)"
wait_bg 103-gamma
check "AC3: UI background lane warns: no dev-server pane" "$(yes_if grep -qi 'no dev-server pane' <<< "$out")"
check "AC3: UI background lane warns: no ui-taste gate" "$(yes_if grep -qi 'no ui-taste gate' <<< "$out")"
out="$(lane start 101 --background)"
wait_bg 101-alpha
check "AC3: non-UI background lane gets no UI warning" "$(yes_if not grep -qi 'ui-taste' <<< "$out")"

# AC4: a fourth lane is refused while three worktrees exist; resume still works
mock_reset
out="$(lane start 104 delta)"; rc=$?
check "AC4: fourth pane lane is refused" "$(yes_if bash -c '[[ $1 -ne 0 && ! -d "$2" ]]' _ "$rc" "$(wt 104-delta)")"
check "AC4: refusal names the three open lanes" \
  "$(yes_if bash -c 'grep -q 101-alpha <<< "$1" && grep -q 102-beta <<< "$1" && grep -q 103-gamma <<< "$1"' _ "$out")"
out="$(lane start 104 delta --background)"; rc=$?
check "AC4: fourth background lane is refused" "$(yes_if bash -c '[[ $1 -ne 0 && ! -d "$2" ]]' _ "$rc" "$(wt 104-delta)")"
check "AC4: no pane opened for a refused lane" "$(yes_if [ "$(splits)" -eq 0 ])"
out="$(lane start 101 --background)"; rc=$?
wait_bg 101-alpha
check "AC4: resuming an existing lane is still allowed" "$(yes_if [ "$rc" -eq 0 ])"

# AC5: a blocked: signal reaches the foreman pane; reply resumes the same session
mock_reset
echo "blocked: need the API key" > "$mock/signal"
lane start 101 --background > /dev/null
wait_bg 101-alpha
sid="$(env_get 101-alpha LANE_SESSION_ID)"
check "AC5: background blocked: reaches the foreman pane" "$(yes_if sent 'Lane #101: blocked: need the API key')"
rm -f "$mock/signal"
out="$(lane reply 101 "use the staging key")"; rc=$?
wait_bg 101-alpha
check "AC5: reply exits 0 and says the lane is working again" "$(yes_if bash -c '[[ $1 -eq 0 ]] && grep -qi "resumed" <<< "$2"' _ "$rc" "$out")"
check "AC5: reply runs claude -p --resume <id> with the answer" \
  "$(yes_if bash -c 'grep -qx -- -p <<< "$1" && grep -qx -- --resume <<< "$1" && grep -qxF -- "$2" <<< "$1" && grep -qxF "use the staging key" <<< "$1"' _ "$(last_argv)" "$sid")"

# AC6: reply refuses while the lane process still runs, naming lane and PID
mock_reset
echo 30 > "$mock/sleep"
calls_before="$(cat "$mock/claude.calls")"
lane reply 101 "first" > /dev/null
pid="$(env_get 101-alpha LANE_PID)"
# The runner starts claude asynchronously; wait for it so the count below is stable.
i=0; while [[ "$(cat "$mock/claude.calls")" -eq "$calls_before" ]] && (( i < 50 )); do sleep 0.1; i=$((i + 1)); done
calls_before="$(cat "$mock/claude.calls")"
out="$(lane reply 101 "second")"; rc=$?
check "AC6: reply to a running lane is refused" "$(yes_if [ "$rc" -ne 0 ])"
check "AC6: refusal names the lane and the PID" "$(yes_if bash -c 'grep -q "#101" <<< "$1" && grep -qw "$2" <<< "$1"' _ "$out" "$pid")"
sleep 0.5
check "AC6: refused reply starts no second claude" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"

# AC7: an exit that is nonzero or has no signal reports blocked: lane process exited
mock_reset
echo 3 > "$mock/rc"
lane start 101 --background > /dev/null   # also stops the sleeping runner from AC6
wait_bg 101-alpha
check "AC7: nonzero exit reports lane process exited" "$(yes_if sent 'Lane #101: blocked: lane process exited (see .lane.log)')"
check "AC9: restart killed the old runner" "$(yes_if not running "$pid")"
mock_reset
lane start 101 --background > /dev/null
wait_bg 101-alpha
check "AC7: zero exit without a signal reports lane process exited" "$(yes_if sent 'Lane #101: blocked: lane process exited (see .lane.log)')"
mock_reset
echo "handoff: PR #5 ready for review" > "$mock/signal"
lane start 101 --background > /dev/null
wait_bg 101-alpha
check "AC7: a clean exit with a signal reports no process exit" "$(yes_if not grep -q 'lane process exited' "$REX_LOG")"

# AC8: a tool call outside the allowlist reports blocked: tool denied
mock_reset
touch "$mock/denied"
lane start 101 --background > /dev/null
wait_bg 101-alpha
check "AC8: a denied tool reports blocked: tool denied" "$(yes_if sent 'Lane #101: blocked: tool denied, see .lane.log')"

# AC9: restarting a background lane kills the old PID, clears signals, updates Rex coords, no pane
mock_reset
echo 30 > "$mock/sleep"
lane start 101 --background > /dev/null
old_pid="$(env_get 101-alpha LANE_PID)"
echo "blocked: stale" > "$(wt 101-alpha)/.lane-signal"
echo "stale" > "$(wt 101-alpha)/.lane-signal-undelivered"
out="$(REX_SESSION=ses2 REX_BLOCK=blk2 lane start 101 --background)"; rc=$?
new_pid="$(env_get 101-alpha LANE_PID)"
check "AC9: restart exits 0" "$(yes_if [ "$rc" -eq 0 ])"
check "AC9: restart kills the old PID" "$(yes_if not running "$old_pid")"
check "AC9: restart clears stale signal files" \
  "$(yes_if bash -c '[[ ! -e "$1/.lane-signal" && ! -e "$1/.lane-signal-undelivered" ]]' _ "$(wt 101-alpha)")"
check "AC9: restart updates the Rex coordinates in .env.lane" \
  "$(yes_if bash -c '[[ $(grep -c "^REX_SESSION_ID=" "$1") -eq 1 && $(grep -c "^FOREMAN_BLOCK=" "$1") -eq 1 ]] && grep -qx REX_SESSION_ID=ses2 "$1" && grep -qx FOREMAN_BLOCK=blk2 "$1"' _ "$(wt 101-alpha)/.env.lane")"
check "AC9: restart relaunches a new process" "$(yes_if bash -c 'kill -0 "$1" && [[ "$1" != "$2" ]]' _ "$new_pid" "$old_pid")"
check "AC9: restart opens no pane" "$(yes_if [ "$(splits)" -eq 0 ])"

# AC10: lane log shows the tail of .lane.log
printf 'line-%s\n' $(seq 1 200) >> "$(wt 101-alpha)/.lane.log"
out="$(lane log 101)"
check "AC10: lane log shows the end of .lane.log" "$(yes_if grep -qx 'line-200' <<< "$out")"
check "AC10: lane log shows only the tail" "$(yes_if not grep -qx 'line-1' <<< "$out")"

# AC11: lane done stops the process and removes worktree and branch, no pane-close error
mock_reset
pid="$(env_get 101-alpha LANE_PID)"
out="$(lane 'done' 101)"; rc=$?
check "AC11: lane done on a background lane exits 0" "$(yes_if [ "$rc" -eq 0 ])"
check "AC11: lane done stops the lane process" "$(yes_if not running "$pid")"
check "AC11: lane done removes the worktree" "$(yes_if [ ! -d "$(wt 101-alpha)" ])"
check "AC11: lane done removes the branch" "$(yes_if not git -C "$repo" rev-parse --verify -q feat/101-alpha)"
check "AC11: lane done tries no pane close" "$(yes_if not grep -q '^block close' "$REX_LOG")"
check "AC11: lane done prints no error" "$(yes_if not grep -qiE 'error|could not' <<< "$out")"

# Review follow-ups on a fresh lane. A stray non-lane dir doesn't count toward the cap.
mock_reset
mkdir -p "$repo/.worktrees/notes"
out="$(lane start 104 delta claude sonnet --background)"; rc=$?
wait_bg 104-delta
check "AC4: a non-lane dir under .worktrees/ doesn't count toward the cap" "$(yes_if [ "$rc" -eq 0 ])"
lane reply 104 "go on" > /dev/null
wait_bg 104-delta
check "AC5: reply keeps the model the lane was started with" "$(yes_if grep -qxF -- sonnet <<< "$(last_argv | grep -xA1 -- --model)")"

mock_reset
echo 30 > "$mock/sleep"
lane start 104 --background > /dev/null
gpid="$(sleep_pid)"
lane start 104 --background > /dev/null
check "AC9: restart kills the old lane's whole process tree" "$(yes_if not running "$gpid")"
gpid="$(sleep_pid)"
lane 'done' 104 --force > /dev/null 2>&1; lane start 104 delta --background > /dev/null; wait_bg 104-delta  # recreate after done
check "AC11: lane done kills the lane's whole process tree" "$(yes_if not running "$gpid")"

mock_reset
echo "blocked: need the deploy key" > "$mock/signal"
touch "$mock/rexfail"
lane start 104 --background > /dev/null
wait_bg 104-delta
check "AC7: an undelivered lane signal is kept, not replaced by the exit message" \
  "$(yes_if grep -qx 'blocked: need the deploy key' "$(wt 104-delta)/.lane-signal")"

mock_reset
touch "$mock/denied"
echo "handoff: PR #6 ready for review" > "$mock/signal"
lane start 104 --background > /dev/null
wait_bg 104-delta
check "AC8: a denial followed by a handoff sends no tool denied" "$(yes_if not grep -q 'tool denied' "$REX_LOG")"

mock_reset
printf 'before\033]52;c;QUFB\007after\n' >> "$(wt 104-delta)/.lane.log"
out="$(lane log 104)"
check "AC10: lane log strips terminal control characters" "$(yes_if bash -c 'grep -q beforeafter <<< "$1" || grep -q "before.*after" <<< "$1"; ! LC_ALL=C grep -q $'"'"'[\033\007]'"'"' <<< "$1"' _ "$out")"

mock_reset
echo orig > "$T/victim"
rm -f "$(wt 104-delta)/.lane.log"; ln -s "$T/victim" "$(wt 104-delta)/.lane.log"
lane reply 104 "again" > /dev/null
wait_bg 104-delta
check "AC5: the runner never appends through a symlinked .lane.log" "$(yes_if [ "$(cat "$T/victim")" == orig ])"

# AC12: docs cover the flag, reply, log and claude --resume <id>
for doc in lane.md foreman.md; do
  f="$SCRIPTS/../docs/agents/$doc"
  for term in '--background' 'scripts/lane reply' 'scripts/lane log' 'claude --resume'; do
    check "AC12: docs/agents/$doc documents $term" "$(yes_if grep -qF -- "$term" "$f")"
  done
done

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == 0 ]] || exit 1
