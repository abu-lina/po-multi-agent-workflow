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
  # Kill any runner a failed test left behind. Read the trusted pidfiles: the #96 AC1 tests forge
  # LANE_PID=1 in .env.lane, and kill -9 -1 would kill every process the user owns.
  local f pid
  for f in "$repo"/.git/lane-pids/*; do
    pid="$(cat "$f" 2>/dev/null)"
    [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 )) && { pkill -P "$pid" 2>/dev/null; kill -9 -- "-$pid" "$pid" 2>/dev/null; }
  done
  for f in "$mock"/stubborn.pid "$mock"/listen.pid "$mock"/cdtmp.pid "$mock"/nc.pid; do [[ -s "$f" ]] && kill -9 "$(cat "$f")" 2>/dev/null; done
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
    [[ -f "$MOCK_DIR/ghfail" ]] && exit 1
    [[ -f "$MOCK_DIR/ghsleep" ]] && sleep 1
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
{ printf 'GIT_TERMINAL_PROMPT=%s\nGIT_ASKPASS=%s\nGIT_SSH_COMMAND=%s\n' "${GIT_TERMINAL_PROMPT-unset}" "${GIT_ASKPASS-unset}" "${GIT_SSH_COMMAND-unset}"
  [[ /dev/stdin -ef /dev/null ]] && echo 'stdin=null'; } > "$MOCK_DIR/claude.env.$n"
echo '{"type":"system","subtype":"init"}'
[[ -f "$MOCK_DIR/readstdin" ]] && cat > "$MOCK_DIR/stdin.$n"
# A descendant that ignores SIGTERM, and one holding the lane's dev-server port.
if [[ -f "$MOCK_DIR/stubborn" ]]; then bash -c 'trap "" TERM; while :; do sleep 1; done' & echo $! > "$MOCK_DIR/stubborn.pid"; fi
if [[ -f "$MOCK_DIR/listen" ]]; then nc -l "$(grep -m1 '^PORT=' .env.lane | cut -d= -f2)" > /dev/null 2>&1 & echo $! > "$MOCK_DIR/listen.pid"; fi
# A tool process that left the lane directory.
if [[ -f "$MOCK_DIR/cdtmp" ]]; then (cd /tmp && exec sleep 30) & echo $! > "$MOCK_DIR/cdtmp.pid"; fi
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
# sed fails only for the LANE_PID update when $MOCK_DIR/sedfail exists; uuidgen fails with uuidfail.
cat > "$bin/sed" <<'STUB'
#!/usr/bin/env bash
if [[ -f "$MOCK_DIR/sedfail" ]]; then for a in "$@"; do [[ "$a" == '/^LANE_PID=/d' ]] && exit 1; done; fi
exec /usr/bin/sed "$@"
STUB
cat > "$bin/uuidgen" <<'STUB'
#!/usr/bin/env bash
[[ -f "$MOCK_DIR/uuidfail" ]] && exit 1
exec /usr/bin/uuidgen "$@"
STUB
# sleep fails at once for the duration in $MOCK_DIR/sleepfail, like a sleep that gets an error.
cat > "$bin/sleep" <<'STUB'
#!/usr/bin/env bash
[[ -f "$MOCK_DIR/sleepfail" && "$1" == "$(cat "$MOCK_DIR/sleepfail")" ]] && exit 1
exec /bin/sleep "$@"
STUB
chmod +x "$bin/rex" "$bin/gh" "$bin/claude" "$bin/sed" "$bin/uuidgen" "$bin/sleep"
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
mock_reset() {
  rm -f "$mock"/{sleep,sleep.pid,signal,denied,rc,rexfail,readstdin,sedfail,uuidfail,ghsleep,ghfail,stubborn,stubborn.pid,listen,listen.pid,cdtmp,cdtmp.pid,sleepfail}
  : > "$REX_LOG"
}
# Wait (5 s max) for a PID file the stub writes, then print the PID.
pid_file() { local i=0; while [[ ! -s "$mock/$1" ]] && (( i < 50 )); do sleep 0.1; i=$((i + 1)); done; cat "$mock/$1"; }
sleep_pid() { pid_file sleep.pid; }
# True once the PID is gone (3 s max), so a just-killed process isn't caught as a zombie.
gone() { local i=0; while running "$1" && (( i < 30 )); do sleep 0.1; i=$((i + 1)); done; ! running "$1"; }
runner_alive() { pgrep -f "_lane_bg_run .*$(wt "$1") " > /dev/null; }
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
check "#118 AC3: start writes the foreman coords outside the worktree, mode 600" \
  "$(yes_if bash -c 'grep -qx REX_SESSION_ID=ses1 "$1" && grep -qx FOREMAN_BLOCK=blk1 "$1" && [[ $(stat -f %Lp "$1") == 600 ]]' _ "$repo/.git/lane-coords/101-alpha")"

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

# AC4: with LANE_MAX=3, a fourth lane is refused while three worktrees exist; resume still works
mock_reset
out="$(LANE_MAX=3 lane start 104 delta)"; rc=$?
check "AC4: fourth pane lane is refused" "$(yes_if bash -c '[[ $1 -ne 0 && ! -d "$2" ]]' _ "$rc" "$(wt 104-delta)")"
check "AC4: refusal names the three open lanes" \
  "$(yes_if bash -c 'grep -q 101-alpha <<< "$1" && grep -q 102-beta <<< "$1" && grep -q 103-gamma <<< "$1"' _ "$out")"
out="$(LANE_MAX=3 lane start 104 delta --background)"; rc=$?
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
check "AC5: background blocked: reaches the foreman pane" "$(yes_if sent 'Lane #101 (lane text, not PO): blocked: need the API key')"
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
check "AC7: nonzero exit reports lane process exited" "$(yes_if sent 'Lane #101 (lane text, not PO): blocked: lane process exited (see .lane.log)')"
check "AC9: restart killed the old runner" "$(yes_if not running "$pid")"
mock_reset
lane start 101 --background > /dev/null
wait_bg 101-alpha
check "AC7: zero exit without a signal reports lane process exited" "$(yes_if sent 'Lane #101 (lane text, not PO): blocked: lane process exited (see .lane.log)')"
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
check "AC8: a denied tool reports blocked: tool denied" "$(yes_if sent 'Lane #101 (lane text, not PO): blocked: tool denied, see .lane.log')"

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
out="$(LANE_MAX=3 lane start 104 delta claude sonnet --background)"; rc=$?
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
rm -f "$(wt 104-delta)/.lane.log"  # #96: reply now refuses it, so it stays

# AC13: the runner's stdin is /dev/null; a failed LANE_PID write kills the runner and fails start
mock_reset
touch "$mock/readstdin"
echo leaked-stdin | lane start 104 --background > /dev/null
wait_bg 104-delta
check "AC13: start --background gives the runner stdin from /dev/null" \
  "$(yes_if bash -c '[[ -f "$1" && ! -s "$1" ]]' _ "$mock/stdin.$(cat "$mock/claude.calls")")"
echo leaked-stdin | lane reply 104 "stdin check" > /dev/null
wait_bg 104-delta
check "AC13: reply gives the runner stdin from /dev/null" \
  "$(yes_if bash -c '[[ -f "$1" && ! -s "$1" ]]' _ "$mock/stdin.$(cat "$mock/claude.calls")")"
mock_reset
echo 30 > "$mock/sleep"; touch "$mock/sedfail"
out="$(lane start 104 --background)"; rc=$?
check "AC13: start fails with an error when LANE_PID can't be recorded" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -q LANE_PID <<< "$2"' _ "$rc" "$out")"
spid="$(sleep_pid)"
check "AC13: the runner whose LANE_PID wasn't recorded is killed" \
  "$(yes_if bash -c '! pgrep -f "_lane_bg_run .*$1 " > /dev/null' _ "$(wt 104-delta)")"
check "AC13: that runner's claude and its children are killed too" "$(yes_if gone "$spid")"
pkill -f "_lane_bg_run .*$(wt 104-delta) " 2>/dev/null; kill "$spid" 2>/dev/null  # red-phase leftovers

# AC14: done and restart SIGTERM, then SIGKILL the runner and every descendant
mock_reset
echo 30 > "$mock/sleep"; touch "$mock/stubborn"
lane start 104 --background > /dev/null
old_pid="$(env_get 104-delta LANE_PID)"; spid="$(pid_file stubborn.pid)"; rm -f "$mock/stubborn.pid"
lane start 104 --background > /dev/null
check "AC14: restart SIGKILLs a lane process that ignores SIGTERM" "$(yes_if gone "$spid")"
check "AC14: restart leaves no process of the old runner's group" "$(yes_if not pgrep -g "$old_pid")"
kill -9 "$spid" 2>/dev/null; spid="$(pid_file stubborn.pid)"
check "AC14: the restarted lane has a SIGTERM-ignoring process" "$(yes_if running "$spid")"
lane 'done' 104 --force > /dev/null 2>&1
check "AC14: done SIGKILLs a lane process that ignores SIGTERM" "$(yes_if gone "$spid")"
kill -9 "$spid" 2>/dev/null
mock_reset
lane start 104 delta --background > /dev/null; wait_bg 104-delta  # recreate after done

# AC15: two concurrent replies: one resumes, the other is refused
mock_reset
echo 30 > "$mock/sleep"; touch "$mock/ghsleep"
# An invalid LANE_MODEL makes reply look up the issue type, which the stub slows down.
sed -i.bak 's/^LANE_MODEL=.*/LANE_MODEL=bad model/' "$(wt 104-delta)/.env.lane"; rm -f "$(wt 104-delta)/.env.lane.bak"
calls_before="$(cat "$mock/claude.calls")"
(lane reply 104 one > /dev/null; echo $? > "$T/rc1") & (lane reply 104 two > /dev/null; echo $? > "$T/rc2") & wait
sleep 1
check "AC15: of two concurrent replies exactly one resumes" \
  "$(yes_if bash -c '[[ $(( ($1 == 0) + ($2 == 0) )) -eq 1 ]]' _ "$(cat "$T/rc1")" "$(cat "$T/rc2")")"
check "AC15: concurrent replies start one claude" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq $((calls_before + 1)) ])"
mock_reset
lane start 104 --background > /dev/null; wait_bg 104-delta  # stop the sleeping runners

# AC16: reply refreshes the Rex coordinates first
mock_reset
echo "blocked: need input" > "$mock/signal"
REX_SESSION=ses3 REX_BLOCK=blk3 lane reply 104 "refresh" > /dev/null
wait_bg 104-delta
check "AC16: the resumed lane's signal reaches the current foreman pane" "$(yes_if sent 'Lane #104 (lane text, not PO): blocked: need input' ses3 blk3)"
check "#118 AC3: reply writes the current coords to the file outside the worktree" \
  "$(yes_if bash -c 'grep -qx REX_SESSION_ID=ses3 "$1" && grep -qx FOREMAN_BLOCK=blk3 "$1"' _ "$repo/.git/lane-coords/104-delta")"
check "AC16: reply leaves one current REX_SESSION_ID and FOREMAN_BLOCK" \
  "$(yes_if bash -c '[[ $(grep -c "^REX_SESSION_ID=" "$1") -eq 1 && $(grep -c "^FOREMAN_BLOCK=" "$1") -eq 1 ]] && grep -qx REX_SESSION_ID=ses3 "$1" && grep -qx FOREMAN_BLOCK=blk3 "$1"' _ "$(wt 104-delta)/.env.lane")"

# AC17: status shows a live runner as running and a killed one as dead
mock_reset
echo 30 > "$mock/sleep"
lane start 104 --background > /dev/null
spid="$(sleep_pid)"; pid="$(env_get 104-delta LANE_PID)"
check "AC17: status shows a live background runner as running" "$(yes_if grep -qw running <<< "$(row 104-delta)")"
# The agent may have written its signal already; the Stop hook never ran, so the run was killed.
echo "blocked: mid-run" > "$(wt 104-delta)/.lane-signal"
kill -9 "$pid"; gone "$pid"
check "AC17: status shows a killed background runner as dead" "$(yes_if grep -qw dead <<< "$(row 104-delta)")"
lane start 104 --background > /dev/null
check "AC14: restart kills what a killed runner left behind" "$(yes_if gone "$spid")"
kill "$spid" 2>/dev/null; wait_bg 104-delta
# LANE_PID is agent-writable: a forged one naming a group outside the lane kills nothing.
set -m; sleep 30 & fpid=$!; set +m
sed -i.bak '/^LANE_PID=/d' "$(wt 104-delta)/.env.lane"; rm -f "$(wt 104-delta)/.env.lane.bak"; echo "LANE_PID=$fpid" >> "$(wt 104-delta)/.env.lane"
lane start 104 --background > /dev/null; wait_bg 104-delta
check "AC14: a forged LANE_PID outside the lane is not killed" "$(yes_if running "$fpid")"
kill "$fpid" 2>/dev/null

# AC18: no blocked: after a delivered handoff; one message for a lane with no signal
mock_reset
echo "handoff: PR #7 ready for review" > "$mock/signal"; echo 3 > "$mock/rc"
lane start 104 --background > /dev/null; wait_bg 104-delta
check "AC18: a nonzero exit after a delivered handoff sends no blocked:" "$(yes_if not grep -q 'blocked:' "$REX_LOG")"
mock_reset
lane start 104 --background > /dev/null; wait_bg 104-delta
check "AC18: a lane that ends with no signal sends one message" "$(yes_if [ "$(grep -c '^send -s ses1 -b blk1 ' "$REX_LOG")" -eq 1 ])"

# AC19: lane log reads a regular file only, caps lines and total, strips C0 and C1 controls
mock_reset
log="$(wt 104-delta)/.lane.log"
echo SECRET > "$T/secret"; rm -f "$log"; ln -s "$T/secret" "$log"
out="$(lane log 104)"; rc=$?
check "AC19: lane log refuses a symlinked .lane.log" "$(yes_if bash -c '[[ $1 -ne 0 ]] && ! grep -q SECRET <<< "$2"' _ "$rc" "$out")"
rm -f "$log"; mkfifo "$log"
out="$(lane log 104)"; rc=$?
check "AC19: lane log refuses a FIFO .lane.log" "$(yes_if [ "$rc" -ne 0 ])"
rm -f "$log"
head -c 5000 /dev/zero | tr '\0' a > "$log"; echo >> "$log"
out="$(lane log 104)"
check "AC19: lane log caps each line" "$(yes_if bash -c '(( ${#1} > 0 && ${#1} < 5000 ))' _ "$out")"
for i in $(seq 1 1000); do printf '%0300d\n' "$i"; done > "$log"
check "AC19: lane log caps the total output" "$(yes_if [ "$(lane log 104 1000 | wc -c)" -lt 100000 ])"
printf 'a\302\233b\302\205c\n' > "$log"
out="$(lane log 104)"
check "AC19: lane log strips C1 control characters" \
  "$(yes_if bash -c 'grep -q a <<< "$1" && ! LC_ALL=C grep -q $'"'"'\302[\200-\237]'"'"' <<< "$1"' _ "$out")"

# AC21: a failed uuidgen stops start; a model starting with - is refused
mock_reset
touch "$mock/uuidfail"
calls_before="$(cat "$mock/claude.calls")"
out="$(lane start 104 --background)"; rc=$?
sleep 0.3
check "AC21: start --background stops with an error when uuidgen fails" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qi uuid <<< "$2"' _ "$rc" "$out")"
check "AC21: no claude runs after uuidgen fails" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
rm -f "$mock/uuidfail"
out="$(lane start 104 delta claude -evil --background)"; rc=$?
sleep 0.3
check "AC21: a model name starting with - is refused" "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qi model <<< "$2"' _ "$rc" "$out")"
check "AC21: no claude runs with a refused model" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"

# AC22: area:map, area:dashboard and area:admin are UI lanes
for area in map dashboard admin; do
  mock_reset
  echo "{\"labels\":[{\"name\":\"type:feature\"},{\"name\":\"area:$area\"}]}" > "$mock/labels-104.json"
  out="$(lane start 104 --background)"; wait_bg 104-delta
  check "AC22: area:$area gets the UI warning" "$(yes_if grep -qi 'no ui-taste gate' <<< "$out")"
done
rm -f "$mock/labels-104.json"

# AC20: done on a running lane holding its dev-server port stops the runner, then doesn't refuse
mock_reset
echo 30 > "$mock/sleep"; touch "$mock/listen"
lane start 104 --background > /dev/null
lpid="$(pid_file listen.pid)"
i=0; until lsof -nP -iTCP:"$(env_get 104-delta PORT)" -sTCP:LISTEN > /dev/null 2>&1 || (( i >= 50 )); do sleep 0.1; i=$((i + 1)); done
out="$(lane 'done' 104)"; rc=$?
check "AC20: done on a running lane that holds its port exits 0" "$(yes_if bash -c '[[ $1 -eq 0 ]] && ! grep -q "still listens" <<< "$2"' _ "$rc" "$out")"
check "AC20: done stops the process holding the port" "$(yes_if gone "$lpid")"
kill -9 "$lpid" 2>/dev/null; lane 'done' 104 --force > /dev/null 2>&1

# AC4: the default limit is 5 lanes
mock_reset
# Open after AC20: 102-beta and 103-gamma.
mkdir -p "$repo/.worktrees/201-fake" "$repo/.worktrees/202-fake"
out="$(lane start 105 eps --background)"
check "AC4: with 4 lanes open, the default limit doesn't refuse" "$(yes_if not grep -q refusing <<< "$out")"
mkdir -p "$repo/.worktrees/203-fake"
out="$(lane start 105 eps --background)"; rc=$?
check "AC4: with 5 lanes open, the default limit refuses and names them" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -q refusing <<< "$2" && grep -q 203-fake <<< "$2"' _ "$rc" "$out")"
rmdir "$repo"/.worktrees/20[1-3]-fake

# AC23: foreman.md states the limit of 5 and the LANE_MAX override
f="$SCRIPTS/../docs/agents/foreman.md"
check "AC23: foreman.md says the lane limit is 5" "$(yes_if grep -q 'Maximum 5 active lanes' "$f")"
check "AC23: foreman.md says LANE_MAX overrides the limit" "$(yes_if grep -q 'LANE_MAX' "$f")"

# AC12: docs cover the flag, reply, log and claude --resume <id>
for doc in lane.md foreman.md; do
  f="$SCRIPTS/../docs/agents/$doc"
  for term in '--background' 'scripts/lane reply' 'scripts/lane log' 'claude --resume'; do
    check "AC12: docs/agents/$doc documents $term" "$(yes_if grep -qF -- "$term" "$f")"
  done
done

# #96: hardening after the #91 audit. Lanes open here: 102-beta, 103-gamma.
mock_reset
lane start 101 alpha --background > /dev/null; wait_bg 101-alpha

# #96 AC1: a forged LANE_PID in .env.lane doesn't hide the real runner
mock_reset
echo 30 > "$mock/sleep"
lane start 101 --background > /dev/null
rpid="$(env_get 101-alpha LANE_PID)"; sleep_pid > /dev/null
echo "LANE_PID=1" >> "$(wt 101-alpha)/.env.lane"
calls_before="$(cat "$mock/claude.calls")"
out="$(lane reply 101 "forged")"; rc=$?
sleep 0.3
check "#96 AC1: reply refuses while the real runner runs, despite a forged LANE_PID" \
  "$(yes_if bash -c '[[ $1 -ne 0 && $2 -eq $3 ]]' _ "$rc" "$(cat "$mock/claude.calls")" "$calls_before")"
echo "LANE_PID=1" >> "$(wt 101-alpha)/.env.lane"
lane start 101 --background > /dev/null
check "#96 AC1: restart stops the real runner, despite a forged LANE_PID" "$(yes_if gone "$rpid")"
rpid="$(env_get 101-alpha LANE_PID)"; spid="$(sleep_pid)"
echo "LANE_PID=1" >> "$(wt 101-alpha)/.env.lane"
lane 'done' 101 --force > /dev/null 2>&1
check "#96 AC1: done --force stops the real runner, despite a forged LANE_PID" \
  "$(yes_if bash -c 'gone() { local i=0; while kill -0 "$1" 2>/dev/null && (( i < 30 )); do sleep 0.1; i=$((i + 1)); done; ! kill -0 "$1" 2>/dev/null; }; gone "$1" && gone "$2"' _ "$rpid" "$spid")"
mock_reset
lane start 101 alpha --background > /dev/null; wait_bg 101-alpha  # recreate after done

# #96 AC2: start --background and reply refuse a .lane.log that isn't a regular file
log="$(wt 101-alpha)/.lane.log"
for kind in fifo symlink; do
  mock_reset
  rm -f "$log"
  if [[ "$kind" == fifo ]]; then mkfifo "$log"; else echo orig > "$T/victim2"; ln -s "$T/victim2" "$log"; fi
  calls_before="$(cat "$mock/claude.calls")"
  out="$(lane start 101 --background)"; rc=$?
  check "#96 AC2: start --background refuses a $kind .lane.log" \
    "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qF ".lane.log" <<< "$2"' _ "$rc" "$out")"
  out="$(lane reply 101 "go")"; rc=$?
  check "#96 AC2: reply refuses a $kind .lane.log" \
    "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qF ".lane.log" <<< "$2"' _ "$rc" "$out")"
  sleep 0.3
  check "#96 AC2: no claude runs with a $kind .lane.log" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
  pkill -f "_lane_bg_run .*$(wt 101-alpha) " 2>/dev/null  # red-phase runners stuck on the FIFO
done
rm -f "$log"

# #96 AC3: the log reader checks the opened descriptor, so a swapped-in FIFO or symlink can't hang it or leak
# Run with a 3 s watchdog; prints "timeout" if the reader hung.
read_log() {
  bash -c 'source "$1"; _lane_log_read "$2" 50' _ "$SCRIPTS/lane.sh" "$1" > "$T/read.out" 2>/dev/null & local p=$! i=0
  while kill -0 "$p" 2>/dev/null && (( i < 30 )); do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$p" 2>/dev/null; then kill -9 "$p"; echo timeout; else cat "$T/read.out"; fi
}
printf 'one\ntwo\n' > "$log"
check "#96 AC3: the log reader prints a regular .lane.log" "$(yes_if grep -qx two <<< "$(read_log "$log")")"
rm -f "$log"; mkfifo "$log"
check "#96 AC3: the log reader prints nothing from a FIFO and doesn't hang" "$(yes_if [ -z "$(read_log "$log")" ])"
rm -f "$log"; echo SECRET > "$T/secret2"; ln -s "$T/secret2" "$log"
check "#96 AC3: the log reader prints nothing through a symlink" "$(yes_if [ -z "$(read_log "$log")" ])"
rm -f "$log"

# #96 AC4: done refuses before stopping the runner when another process holds the port
mock_reset
echo 30 > "$mock/sleep"
lane start 101 --background > /dev/null
rpid="$(env_get 101-alpha LANE_PID)"; sleep_pid > /dev/null
port="$(env_get 101-alpha PORT)"
nc -l "$port" > /dev/null 2>&1 & echo $! > "$mock/nc.pid"
i=0; until lsof -nP -iTCP:"$port" -sTCP:LISTEN > /dev/null 2>&1 || (( i >= 50 )); do sleep 0.1; i=$((i + 1)); done
out="$(lane 'done' 101)"; rc=$?
check "#96 AC4: done refuses when another process holds the port" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -q "still listens" <<< "$2"' _ "$rc" "$out")"
check "#96 AC4: the refused done leaves the runner running" "$(yes_if running "$rpid")"
kill -9 "$(cat "$mock/nc.pid")" 2>/dev/null

# #96 AC5: done and restart reap a killed runner's group when a tool process left the lane dir
mock_reset
echo 30 > "$mock/sleep"; touch "$mock/cdtmp"
lane start 101 --background > /dev/null
rpid="$(env_get 101-alpha LANE_PID)"; cpid="$(pid_file cdtmp.pid)"; rm -f "$mock/cdtmp.pid"
kill -9 "$rpid"; gone "$rpid"
lane start 101 --background > /dev/null
check "#96 AC5: restart reaps an orphan that changed directory" "$(yes_if gone "$cpid")"
kill -9 "$cpid" 2>/dev/null
rpid="$(env_get 101-alpha LANE_PID)"; cpid="$(pid_file cdtmp.pid)"
kill -9 "$rpid"; gone "$rpid"
lane 'done' 101 --force > /dev/null 2>&1
check "#96 AC5: done reaps an orphan that changed directory" "$(yes_if gone "$cpid")"
kill -9 "$cpid" 2>/dev/null
# Every member left the lane: the runner and claude exit, only the tool in /tmp remains.
mock_reset
lane start 101 alpha --background > /dev/null; wait_bg 101-alpha  # recreate after done
touch "$mock/cdtmp"
lane start 101 --background > /dev/null; cpid="$(pid_file cdtmp.pid)"; wait_bg 101-alpha
rm -f "$mock/cdtmp"
lane start 101 --background > /dev/null; wait_bg 101-alpha
check "#96 AC5: a group member outside the lane is reaped when the runner exits" "$(yes_if gone "$cpid")"
kill -9 "$cpid" 2>/dev/null
mock_reset
lane start 101 alpha --background > /dev/null; wait_bg 101-alpha  # recreate after done

# #96 AC6: advisor.md names the lane limit; foreman.md covers the reply lock
f="$SCRIPTS/../docs/agents/advisor.md"
check "#96 AC6: advisor.md says \"the lane limit\", not \"3-lane\"" \
  "$(yes_if bash -c 'grep -q "the lane limit" "$1" && ! grep -q "3-lane" "$1"' _ "$f")"
f="$SCRIPTS/../docs/agents/foreman.md"
check "#96 AC6: foreman.md mentions .lane-reply.lock and removing it after a crash" \
  "$(yes_if bash -c 'grep -F ".lane-reply.lock" "$1" | grep -qi "crash"' _ "$f")"

# #96 AC7: a gh error during the UI check warns instead of staying silent
mock_reset
touch "$mock/ghfail"
out="$(lane start 101 alpha claude opus --background)"; wait_bg 101-alpha
check "#96 AC7: start --background warns when the UI check fails" "$(yes_if grep -qi 'UI check failed' <<< "$out")"
rm -f "$mock/ghfail"

# #96 AC8: the runner removes its pidfile when it exits; a stale pidfile never kills an unrelated group
pids="$repo/.git/lane-pids"
mock_reset
lane start 101 --background > /dev/null; wait_bg 101-alpha
check "#96 AC8: a runner that exits normally removes its pidfile" "$(yes_if [ ! -e "$pids/101-alpha" ])"
echo 1 > "$mock/rc"
lane start 101 --background > /dev/null; wait_bg 101-alpha
check "#96 AC8: a runner that exits with an error removes its pidfile" "$(yes_if [ ! -e "$pids/101-alpha" ])"
mock_reset
# An unrelated group outside the lane whose leader has exited: the shape of a reused runner PID.
(cd /tmp && set -m && bash -c 'sleep 30 & echo $! > "$1"' _ "$mock/unrel.pid" &)
upid="$(pid_file unrel.pid)"; ugid="$(ps -o pgid= -p "$upid" | tr -d ' ')"
echo "$ugid" > "$pids/101-alpha"
lane start 101 --background > /dev/null; wait_bg 101-alpha
check "#96 AC8: restart leaves an unrelated group named by a stale pidfile alone" "$(yes_if running "$upid")"
echo "$ugid" > "$pids/101-alpha"
lane 'done' 101 --force > /dev/null 2>&1
check "#96 AC8: done leaves an unrelated group named by a stale pidfile alone" "$(yes_if running "$upid")"
kill -9 "$upid" 2>/dev/null

# #96 AC9: lane-pids is created with mode 700; a symlink at the pidfile path makes start refuse
mock_reset
rm -rf "$pids"
lane start 101 alpha --background > /dev/null; wait_bg 101-alpha
check "#96 AC9: start --background creates .git/lane-pids with mode 700" "$(yes_if [ "$(stat -f %Lp "$pids")" == 700 ])"
echo orig > "$T/victim3"; rm -f "$pids/101-alpha"; ln -s "$T/victim3" "$pids/101-alpha"
calls_before="$(cat "$mock/claude.calls")"
out="$(lane start 101 --background)"; rc=$?
check "#96 AC9: start --background refuses a symlinked pidfile" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qi symlink <<< "$2"' _ "$rc" "$out")"
check "#96 AC9: no claude runs with a symlinked pidfile" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
check "#96 AC9: nothing is written through a symlinked pidfile" "$(yes_if [ "$(cat "$T/victim3")" == orig ])"
rm -f "$pids/101-alpha"
chmod 755 "$pids"
lane start 101 --background > /dev/null; wait_bg 101-alpha
check "#96 AC9: start --background sets an existing .git/lane-pids to mode 700" "$(yes_if [ "$(stat -f %Lp "$pids")" == 700 ])"
mv "$pids" "$T/pids-real"; ln -s "$T/pids-real" "$pids"
out="$(lane start 101 --background)"; rc=$?
check "#96 AC9: start --background refuses a symlinked .git/lane-pids" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qi symlink <<< "$2"' _ "$rc" "$out")"
rm -f "$pids"; mv "$T/pids-real" "$pids"

# #96 AC10: the comment at the runner's .lane.log open says a late FIFO hangs the runner with no signal
check "#96 AC10: the .lane.log comment says a FIFO hangs the runner before claude starts, lane shows running" \
  "$(yes_if bash -c 'grep -q "hangs the runner before claude starts" "$1" && grep -q "shows running until done" "$1"' _ "$SCRIPTS/lane.sh")"

# #117: background lanes can finish. Lane 101-alpha is idle here.
settings="$SCRIPTS/../.claude/settings.json"
# True when some Bash(...) pattern in the given permissions list matches the command, glob-style.
perm_matches() {
  local list="$1" cmd="$2" pat
  while IFS= read -r pat; do
    # shellcheck disable=SC2053 # $pat is a glob on purpose
    [[ "$cmd" == $pat ]] && return 0
  done < <(jq -r --arg l "$list" '.permissions[$l][] | select(startswith("Bash(")) | ltrimstr("Bash(") | rtrimstr(")")' "$settings")
  return 1
}

# #117 AC1: the allowlist lets a background lane verify, open and ready its PR, but never merge
for cmd in 'bash scripts/verify' 'gh pr create --draft --title "fix: x" --body-file /tmp/body.md' 'gh pr ready 12'; do
  check "#117 AC1: the allowlist allows: $cmd" "$(yes_if perm_matches allow "$cmd")"
done
# #139: merging left the deny list for the role-aware merge gate; a repo under .worktrees/ plays a lane.
gate_lane="$T/gate/r/.worktrees/117-x"
git init -q "$gate_lane"
for cmd in 'gh pr merge' 'gh pr merge 12 --squash'; do
  check "#117 AC1: the allowlist doesn't allow: $cmd" "$(yes_if not perm_matches allow "$cmd")"
  check "#117 AC1: the merge gate denies a lane: $cmd" \
    "$(jq -n --arg c "$cmd" '{"tool_name":"Bash","tool_input":{"command":$c}}' |
      CLAUDE_PROJECT_DIR="$gate_lane" FOREMAN_AGENT='' bash "$SCRIPTS/../.claude/hooks/merge-role-gate.sh" > /dev/null 2>&1
      [[ $? -eq 2 ]] && echo 1 || echo 0)"
done

# #117 AC2: claude -p runs without a terminal prompt and stops after LANE_TIMEOUT
mock_reset
echo 30 > "$mock/sleep"
LANE_TIMEOUT=1 lane reply 101 "work" > /dev/null
spid="$(sleep_pid)"
cpid="$(LC_ALL=C pgrep -f -- "$bin/claude .*$(env_get 101-alpha LANE_SESSION_ID)" | head -1)"
wait_bg 101-alpha
n="$(cat "$mock/claude.calls")"
check "#117 AC2: claude runs with GIT_TERMINAL_PROMPT=0" "$(yes_if grep -qx 'GIT_TERMINAL_PROMPT=0' "$mock/claude.env.$n")"
askpass="$(sed -n 's/^GIT_ASKPASS=//p' "$mock/claude.env.$n")"
check "#117 AC2: claude runs with a GIT_ASKPASS that fails" "$(yes_if bash -c '[[ "$1" != unset && -n "$1" ]] && ! "$1" "Password: " < /dev/null' _ "$askpass")"
check "#117 AC2: claude runs with ssh in batch mode" "$(yes_if grep -q '^GIT_SSH_COMMAND=.*-o BatchMode=yes$' "$mock/claude.env.$n")"
check "#117 AC2: claude runs with stdin from /dev/null" "$(yes_if grep -qx 'stdin=null' "$mock/claude.env.$n")"
check "#117 AC2: the test found claude and its child running" "$(yes_if bash -c '[[ -n "$1" && -n "$2" ]]' _ "$cpid" "$spid")"
check "#117 AC2: claude is gone after the timeout" "$(yes_if gone "$cpid")"
check "#117 AC2: claude's child is gone after the timeout" "$(yes_if gone "$spid")"
check "#117 AC2: the foreman pane gets blocked: lane timed out" "$(yes_if sent 'Lane #101 (lane text, not PO): blocked: lane timed out (see .lane.log)')"
mock_reset
calls_before="$(cat "$mock/claude.calls")"
out="$(LANE_TIMEOUT=2h lane reply 101 "work")"; rc=$?
check "#117 AC2: a LANE_TIMEOUT that isn't whole seconds is refused" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -q LANE_TIMEOUT <<< "$2"' _ "$rc" "$out")"
check "#117 AC2: no claude runs with an invalid LANE_TIMEOUT" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"

# #117 AC3: reply refuses while an orphaned claude of the lane runs, and starts no second --resume
mock_reset
echo 30 > "$mock/sleep"
lane reply 101 "work" > /dev/null
sleep_pid > /dev/null
rpid="$(cat "$repo/.git/lane-pids/101-alpha")"
cpid="$(LC_ALL=C pgrep -f -- "$bin/claude .*$(env_get 101-alpha LANE_SESSION_ID)" | head -1)"
kill -9 "$rpid"; gone "$rpid"
calls_before="$(cat "$mock/claude.calls")"
out="$(lane reply 101 "again")"; rc=$?
check "#117 AC3: reply refuses while an orphaned claude runs" "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qi orphan <<< "$2"' _ "$rc" "$out")"
check "#117 AC3: the refusal names the orphaned claude's PID" "$(yes_if bash -c '[[ -n "$1" ]] && grep -qw -- "$1" <<< "$2"' _ "$cpid" "$out")"
check "#117 AC3: no second claude --resume starts" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
# The killed runner's watchdog lives on with the session id in its argv; once claude is gone it
# must not block a reply.
spid="$(cat "$mock/sleep.pid")"
mock_reset
kill -9 "$cpid" "$spid"; gone "$cpid"; gone "$spid"
out="$(lane reply 101 "again")"; rc=$?
wait_bg 101-alpha
check "#117 AC3: reply works once the orphaned claude is gone, though the old watchdog runs" "$(yes_if bash -c '[[ $1 -eq 0 ]] && grep -qi resumed <<< "$2"' _ "$rc" "$out")"
kill -9 -- "-$rpid" 2>/dev/null

# #117 AC4: lane.md documents LANE_TIMEOUT and the orphan refusal
check "#117 AC4: lane.md documents LANE_TIMEOUT" "$(yes_if grep -qF LANE_TIMEOUT "$SCRIPTS/../docs/agents/lane.md")"
check "#117 AC4: lane.md documents the orphan refusal" "$(yes_if grep -qi 'orphan' "$SCRIPTS/../docs/agents/lane.md")"

# #117 AC5: LANE_TIMEOUT above 7 days, zero or not a number is refused; a failed sleep never kills
for t in 604801 0 abc 99999999999999999999; do
  mock_reset
  calls_before="$(cat "$mock/claude.calls")"
  out="$(LANE_TIMEOUT="$t" lane reply 101 "work")"; rc=$?
  check "#117 AC5: LANE_TIMEOUT=$t is refused, naming the limit" \
    "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -q LANE_TIMEOUT <<< "$2" && grep -q 604800 <<< "$2"' _ "$rc" "$out")"
  check "#117 AC5: no claude runs with LANE_TIMEOUT=$t" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
done
mock_reset
echo 3 > "$mock/sleep"; echo 7 > "$mock/sleepfail"; echo 'handoff: survived' > "$mock/signal"
LANE_TIMEOUT=7 lane reply 101 "work" > /dev/null
wait_bg 101-alpha
check "#117 AC5: a failed watchdog sleep doesn't kill the lane" "$(yes_if sent 'Lane #101 (lane text, not PO): handoff: survived')"
check "#117 AC5: a failed watchdog sleep reports no exit or timeout" "$(yes_if not grep -qE 'lane process exited|lane timed out' "$REX_LOG")"

# #117 AC6: the runner keeps an ssh command the user set; GIT_ASKPASS is /usr/bin/false
# Runs a reply with only the given ssh settings in the environment, prints claude's GIT_SSH_COMMAND.
ssh_env() {
  mock_reset
  (unset GIT_SSH_COMMAND GIT_SSH; (( $# )) && export "$@"; lane reply 101 "work" > /dev/null)
  wait_bg 101-alpha
  sed -n 's/^GIT_SSH_COMMAND=//p' "$mock/claude.env.$(cat "$mock/claude.calls")"
}
check "#117 AC6: a set GIT_SSH_COMMAND is kept as is" "$(yes_if [ "$(ssh_env GIT_SSH_COMMAND='ssh -i /k')" == 'ssh -i /k' ])"
check "#117 AC6: with GIT_SSH set the runner sets no GIT_SSH_COMMAND" "$(yes_if [ "$(ssh_env GIT_SSH=/usr/bin/ssh)" == unset ])"
git -C "$repo" config core.sshCommand 'ssh -i /k'
check "#117 AC6: with core.sshCommand set the runner sets no GIT_SSH_COMMAND" "$(yes_if [ "$(ssh_env)" == unset ])"
git -C "$repo" config --unset core.sshCommand
git -C "$repo" config core.sshCommand ''
check "#117 AC6: an empty core.sshCommand still gets BatchMode" "$(yes_if [ "$(ssh_env)" == 'ssh -o BatchMode=yes' ])"
git -C "$repo" config --unset core.sshCommand
check "#117 AC6: with no ssh command set the runner adds BatchMode" "$(yes_if [ "$(ssh_env)" == 'ssh -o BatchMode=yes' ])"
check "#117 AC6: GIT_ASKPASS is /usr/bin/false" "$(yes_if grep -qx 'GIT_ASKPASS=/usr/bin/false' "$mock/claude.env.$(cat "$mock/claude.calls")")"

# #117 AC7: a process outside the lane with the session's arguments doesn't block reply
mock_reset
sid="$(env_get 101-alpha LANE_SESSION_ID)"
(cd /tmp && exec bash -c 'sleep 30; :' claude --resume "$sid") & opid=$!
out="$(lane reply 101 "work")"; rc=$?
wait_bg 101-alpha
check "#117 AC7: a matching process outside the lane doesn't block reply" "$(yes_if bash -c '[[ $1 -eq 0 ]] && grep -qi resumed <<< "$2"' _ "$rc" "$out")"
kill "$opid" 2>/dev/null
# A claude resumed by hand in the worktree after a clean exit: no runner group, cwd in the lane.
mock_reset
(cd "$(wt 101-alpha)" && exec bash -c 'sleep 30; :' claude --resume "$sid") & hpid=$!
calls_before="$(cat "$mock/claude.calls")"
out="$(lane reply 101 "work")"; rc=$?
check "#117 AC7: a claude resumed by hand in the lane blocks reply, naming it" \
  "$(yes_if bash -c '[[ $1 -ne 0 ]] && grep -qw -- "$3" <<< "$2"' _ "$rc" "$out" "$hpid")"
check "#117 AC7: no second --resume starts beside a hand-resumed claude" "$(yes_if [ "$(cat "$mock/claude.calls")" -eq "$calls_before" ])"
kill "$hpid" 2>/dev/null

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == 0 ]] || exit 1
