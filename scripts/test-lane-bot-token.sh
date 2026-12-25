#!/usr/bin/env bash
# Tests for #121: lanes run gh and git push with a Write-only bot token from the keychain.
# Run directly: bash scripts/test-lane-bot-token.sh
# Tests never touch a real keychain: LANE_TEST_MODE=1 points scripts/lane at a stub security.

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${SCRIPTS%/scripts}"
LANE="$SCRIPTS/lane"
FAKE='github_pat_FAKE0123456789abcdefTESTTOKEN'

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null 2>&1; then echo 1; else echo 0; fi; }
not() { ! "$@"; }

T="$(cd "$(mktemp -d)" && pwd -P)"
bin="$T/bin"; mock="$T/mock"; repo="$T/repo"; origin="$T/origin.git"
mkdir -p "$bin" "$mock/keychain"
cleanup() {
  local f pid
  touch "$mock/release"
  for f in "$repo"/.git/lane-pids/*; do
    pid="$(cat "$f" 2>/dev/null)"
    [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 )) && { pkill -P "$pid" 2>/dev/null; kill -9 -- "-$pid" "$pid" 2>/dev/null; }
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

export LANE_TEST_MODE=1 LANE_KEYCHAIN_SERVICE=test-po-lane-bot LANE_SECURITY_BIN="$bin/security"
export REX_SESSION=ses1 REX_BLOCK=blk1 MOCK_DIR="$mock" REX_LOG="$mock/rex.log" GH_LOG="$mock/gh.log" FAKE
unset GH_TOKEN LANE_REQUIRE_BOT GIT_CONFIG_COUNT
: > "$REX_LOG"; : > "$GH_LOG"; echo 0 > "$mock/claude.calls"

# security: a keychain stand-in, one file per service. add-generic-password with a bare -w reads the
# secret from stdin, like the hidden TTY prompt of the real one.
cat > "$bin/security" <<'STUB'
#!/usr/bin/env bash
KC="$MOCK_DIR/keychain"; mkdir -p "$KC"
printf '%s\n' "$*" >> "$MOCK_DIR/security.log"
sub="$1"; shift; svc=""; wval=""; hasw=0
while [[ $# -gt 0 ]]; do
  case "$1" in -s) svc="$2"; shift ;; -a) shift ;; -w) hasw=1; if [[ $# -gt 1 && "$2" != -* ]]; then wval="$2"; shift; fi ;; esac
  shift
done
case "$sub" in
  find-generic-password) [[ -f "$KC/$svc" ]] || exit 44; [[ "$hasw" == 1 ]] && cat "$KC/$svc" ;;
  add-generic-password) [[ -z "$wval" ]] && read -r wval; printf '%s\n' "$wval" > "$KC/$svc" ;;
  delete-generic-password) [[ -f "$KC/$svc" ]] || exit 44; rm -f "$KC/$svc" ;;
esac
exit 0
STUB
# gh: logs whether it ran with the bot token; `api user` answers the login that token belongs to.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
tok=none; [[ -n "${GH_TOKEN:-}" ]] && tok=other; [[ "${GH_TOKEN:-}" == "$FAKE" ]] && tok=bot
printf 'tok=%s %s\n' "$tok" "$*" >> "$GH_LOG"
case "$1 $2" in
  "api user") if [[ "$tok" == bot ]]; then echo noah-yaneel; else echo abu-lina; fi ;;
  "issue view") echo type:feature ;;
  "auth git-credential") [[ "$tok" == bot ]] && printf 'username=x-access-token\npassword=%s\n' "$GH_TOKEN" ;;
esac
exit 0
STUB
# rex: the pane command (last argument of split) goes to $MOCK_DIR/split.cmd.
cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REX_LOG"
case "$1" in
  split) printf '%s\n' "${@: -1}" > "$MOCK_DIR/split.cmd"; printf '{"block_ids":["blk9"]}\n' ;;
  capture) printf '─────\n❯ \n' ;;
esac
exit 0
STUB
# The owner's global git config: a helper that answers with the owner's secret. The lane must reset it.
mkdir -p "$mock/home"
printf '[credential]\n\thelper = "!f() { echo username=owner; echo password=OWNERSECRET; }; f"\n' > "$mock/home/.gitconfig"
# claude: records what the lane process sees, never the token value itself. Its git reads only the fake owner
# config above (HOME, no system config), so the real user's helpers never answer. With $MOCK_DIR/hold it
# waits (5 s max) for $MOCK_DIR/release, so a test can look at ps while it runs.
cat > "$bin/claude" <<'STUB'
#!/usr/bin/env bash
n=$(( $(cat "$MOCK_DIR/claude.calls") + 1 )); echo "$n" > "$MOCK_DIR/claude.calls"
tok=none; [[ -n "${GH_TOKEN:-}" ]] && tok=other; [[ "${GH_TOKEN:-}" == "$FAKE" ]] && tok=bot
export HOME="$MOCK_DIR/home" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false
{ printf 'GH_TOKEN=%s\n' "$tok"
  printf 'helper=%s\n' "$(git config --get-all credential.https://github.com.helper | tr '\n' '|')"
  printf 'login=%s\n' "$(GH_LOG="$MOCK_DIR/gh-lane.log" gh api user --jq .login)"
  printf 'cred=%s\n' "$(printf 'protocol=https\nhost=github.com\n\n' | GH_LOG="$MOCK_DIR/gh-lane.log" git credential fill 2>/dev/null | grep -c "^password=$FAKE$")"
} > "$MOCK_DIR/claude.env.$n.tmp"
mv "$MOCK_DIR/claude.env.$n.tmp" "$MOCK_DIR/claude.env.$n"
if [[ -f "$MOCK_DIR/hold" ]]; then i=0; while [[ ! -f "$MOCK_DIR/release" ]] && (( i++ < 50 )); do sleep 0.1; done; fi
echo '{"type":"result","subtype":"success","permission_denials":[]}'
echo 'handoff: PR #1 ready for review' > .lane-signal
exit 0
STUB
chmod +x "$bin/security" "$bin/gh" "$bin/rex" "$bin/claude"

lane() { (cd "$repo" && PATH="$bin:$PATH" bash "$LANE" "$@" 2>&1); }
wt() { echo "$repo/.worktrees/$1"; }
env_get() { grep "^$2=" "$(wt "$1")/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-; }
set_token() { printf '%s\n' "$FAKE" > "$mock/keychain/$LANE_KEYCHAIN_SERVICE"; }
clear_token() { rm -f "$mock/keychain/$LANE_KEYCHAIN_SERVICE"; }
claude_env() { cat "$mock/claude.env.$(cat "$mock/claude.calls")" 2>/dev/null; }
# Run the pane command rex was given, as the pane's shell would.
run_pane() { (PATH="$bin:$PATH" bash -c "$(cat "$mock/split.cmd")" > /dev/null 2>&1); }
wait_file() { local i=0; while [[ ! -f "$1" ]] && (( i++ < 50 )); do sleep 0.1; done; [[ -f "$1" ]]; }
wait_bg() { local pid i=0; pid="$(env_get "$1" LANE_PID)"; while [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && (( i++ < 50 )); do sleep 0.1; done; }
no_token_in() { ! LC_ALL=C grep -raqF -- "$FAKE" "$@"; }

# AC1: scripts/lane token stores the token through the keychain prompt; --check names the login
clear_token; : > "$mock/security.log"
out="$(printf '%s\n' "$FAKE" | lane token)"; rc=$?
check "AC1: scripts/lane token exits 0" "$(yes_if [ "$rc" -eq 0 ])"
check "AC1: the token lands in the keychain item" "$(yes_if grep -qxF -- "$FAKE" "$mock/keychain/$LANE_KEYCHAIN_SERVICE")"
check "AC1: security prompts for the value itself (bare -w, token never an argument)" \
  "$(yes_if grep -qE '^add-generic-password .*-w$' "$mock/security.log")"
check "#119 AC5: the scripts/lane token prompt asks for a classic token with only the repo scope" \
  "$(yes_if grep -qiE 'classic token.*only the .?repo.? scope' <<< "$out")"
check "#119 AC5: the scripts/lane token prompt says a fine-grained token works once the repos move to an organization" \
  "$(yes_if grep -qiE 'fine-grained.*organi[sz]ation' <<< "$out")"
check "AC1: no security argument and no output holds the token" "$(yes_if no_token_in "$mock/security.log" <(printf '%s' "$out"))"
out="$(lane token --check)"; rc=$?
check "AC1: --check exits 0 and names the bot login" "$({ [ "$rc" -eq 0 ] && [[ "$out" == *noah-yaneel* ]]; } > /dev/null 2>&1 && echo 1 || echo 0)"
check "AC1: --check says it is set" "$(yes_if grep -qi 'set' <<< "$out")"
check "AC1: --check never prints the token" "$(yes_if no_token_in <(printf '%s' "$out"))"
clear_token
out="$(lane token --check)"; rc=$?
check "AC1: --check with no token says not set and fails" "$({ [ "$rc" -ne 0 ] && [[ "$out" == *"not set"* ]]; } > /dev/null 2>&1 && echo 1 || echo 0)"

# AC2: a pane lane and a background lane get GH_TOKEN and the github.com credential helper
set_token; : > "$REX_LOG"; : > "$GH_LOG"; rm -f "$mock/split.cmd"
out="$(lane start 101 alpha)"; rc=$?
check "AC2: pane lane starts" "$({ [ "$rc" -eq 0 ] && [ -f "$mock/split.cmd" ]; } > /dev/null 2>&1 && echo 1 || echo 0)"
run_pane
env_out="$(claude_env)"
check "AC2: pane lane: GH_TOKEN is the bot token" "$(yes_if grep -qx 'GH_TOKEN=bot' <<< "$env_out")"
check "AC2: pane lane: github.com helper is reset, then gh auth git-credential" "$(yes_if grep -qxF 'helper=|!gh auth git-credential|' <<< "$env_out")"
check "AC2: pane lane: git credential fill returns the bot token" "$(yes_if grep -qx 'cred=1' <<< "$env_out")"
check "AC2: pane lane: gh api user reports the bot login" "$(yes_if grep -qx 'login=noah-yaneel' <<< "$env_out")"

: > "$GH_LOG"; touch "$mock/hold"; rm -f "$mock/release"
out="$(lane start 102 beta --background)"; rc=$?
n=$(( $(cat "$mock/claude.calls") + 1 ))
wait_file "$mock/claude.env.$n"
env_out="$(cat "$mock/claude.env.$n" 2>/dev/null)"
check "AC2: background lane starts" "$(yes_if [ "$rc" -eq 0 ])"
check "AC2: background lane: GH_TOKEN is the bot token" "$(yes_if grep -qx 'GH_TOKEN=bot' <<< "$env_out")"
check "AC2: background lane: github.com helper is reset, then gh auth git-credential" "$(yes_if grep -qxF 'helper=|!gh auth git-credential|' <<< "$env_out")"
check "AC2: background lane: gh api user reports the bot login" "$(yes_if grep -qx 'login=noah-yaneel' <<< "$env_out")"

# AC3: the token is in no file, log, argv or runner environment (checked while the runner runs)
runner="$(env_get 102-beta LANE_PID)"
check "AC3: runner command line has no token" "$({ kill -0 "$runner" && no_token_in <(ps -ww -o command= -p "$runner"); } > /dev/null 2>&1 && echo 1 || echo 0)"
check "AC3: runner environment has no token" "$({ kill -0 "$runner" && no_token_in <(ps -wwE -o command= -p "$runner"); } > /dev/null 2>&1 && echo 1 || echo 0)"
pslist="$(ps -ww -ax -o command=)"  # captured first: a grep running beside ps would show the token in its own argv
check "AC3: no process command line has the token" "$(yes_if no_token_in <(printf '%s' "$pslist"))"
touch "$mock/release"; wait_bg 102-beta
check "AC3: .env.lane of both lanes has no token" "$(yes_if no_token_in "$(wt 101-alpha)/.env.lane" "$(wt 102-beta)/.env.lane")"
check "AC3: .lane.log has no token" "$({ [ -f "$(wt 102-beta)/.lane.log" ] && no_token_in "$(wt 102-beta)/.lane.log"; } > /dev/null 2>&1 && echo 1 || echo 0)"
check "AC3: no file in either worktree has the token" "$(yes_if no_token_in "$(wt 101-alpha)" "$(wt 102-beta)")"
check "AC3: the pane command and rex arguments have no token" "$(yes_if no_token_in "$mock/split.cmd" "$REX_LOG")"
rm -f "$mock/hold"

# AC4: no token warns and runs as today; LANE_REQUIRE_BOT=1 refuses before making anything
clear_token; rm -f "$mock/split.cmd"
out="$(lane start 103 gamma)"; rc=$?
check "AC4: no token: lane starts" "$({ [ "$rc" -eq 0 ] && [ -f "$mock/split.cmd" ]; } > /dev/null 2>&1 && echo 1 || echo 0)"
check "AC4: no token: warning names scripts/lane token" "$(yes_if grep -qF "lane runs with the owner's login; run scripts/lane token" <<< "$out")"
run_pane
check "AC4: no token: the lane has no GH_TOKEN and no helper override" "$({ grep -qx 'GH_TOKEN=none' <<< "$(claude_env)" && grep -qx 'helper=' <<< "$(claude_env)"; } > /dev/null 2>&1 && echo 1 || echo 0)"
out="$(lane start 103 --background)"; rc=$?
wait_bg 103-gamma
check "AC4: no token: background lane warns and starts" "$({ [ "$rc" -eq 0 ] && grep -qF "lane runs with the owner's login" <<< "$out"; } > /dev/null 2>&1 && echo 1 || echo 0)"
rm -f "$mock/split.cmd"
out="$(LANE_REQUIRE_BOT=1 lane start 104 delta)"; rc=$?
check "AC4: LANE_REQUIRE_BOT=1: lane start refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "AC4: LANE_REQUIRE_BOT=1: message names scripts/lane token" "$(yes_if grep -qF 'scripts/lane token' <<< "$out")"
check "AC4: LANE_REQUIRE_BOT=1: no worktree and no pane" "$({ [ ! -d "$(wt 104-delta)" ] && [ ! -f "$mock/split.cmd" ]; } > /dev/null 2>&1 && echo 1 || echo 0)"

# AC4 (review): an unreadable token never quietly falls back to the owner when LANE_REQUIRE_BOT=1
printf 'bad token;rm\n' > "$mock/keychain/$LANE_KEYCHAIN_SERVICE"
calls="$(cat "$mock/claude.calls")"
LANE_REQUIRE_BOT=1 lane start 103 --background > /dev/null; wait_bg 103-gamma
check "AC4: malformed token with LANE_REQUIRE_BOT=1: claude never starts" "$(yes_if [ "$(cat "$mock/claude.calls")" == "$calls" ])"
lane start 103 --background > /dev/null; wait_bg 103-gamma
check "AC4: malformed token without LANE_REQUIRE_BOT: lane runs with no GH_TOKEN" "$(yes_if grep -qx 'GH_TOKEN=none' <<< "$(claude_env)")"
clear_token
out="$(LANE_REQUIRE_BOT=1 lane reply 103 'go on')"; rc=$?
check "AC4: LANE_REQUIRE_BOT=1: lane reply refuses with no token" "$({ [ "$rc" -ne 0 ] && grep -qF 'scripts/lane token' <<< "$out"; } > /dev/null 2>&1 && echo 1 || echo 0)"
out="$(cd "$repo" && PATH="$bin:$PATH" bash "$SCRIPTS/lane.sh" token --check 2>&1)"
check "AC1: scripts/lane.sh token --check works when run directly" "$(yes_if grep -qF 'not set' <<< "$out")"

# AC5: the foreman's gh keeps the owner login; nothing leaks into the calling shell
set_token; : > "$GH_LOG"
lane start 103 --background > /dev/null; wait_bg 103-gamma
check "AC5: every gh call lane start makes on the foreman side runs without GH_TOKEN" \
  "$({ [ -s "$GH_LOG" ] && not grep -qv '^tok=none ' "$GH_LOG"; } > /dev/null 2>&1 && echo 1 || echo 0)"
leak="$(cd "$repo" && PATH="$bin:$PATH" bash -c 'source "$1"; lane 103 --background > /dev/null 2>&1; printf "%s|%s|%s" "${GH_TOKEN-unset}" "${GIT_CONFIG_COUNT-unset}" "$(GH_LOG=/dev/null gh api user)"' _ "$SCRIPTS/lane.sh")"
wait_bg 103-gamma
check "AC5: a bash that sourced lane.sh and started a lane keeps no GH_TOKEN or git config ($leak)" \
  "$(yes_if [ "$leak" == 'unset|unset|abu-lina' ])"

# AC6: docs
rule9="$(grep -E '^9\. ' "$ROOT/AGENTS.md")"
check "AC6: AGENTS.md rule 9 keeps owner voice for commits and PR text" "$(yes_if grep -qiE 'read as (if )?written by the (repo )?owner' <<< "$rule9")"
check "AC6: AGENTS.md rule 9 says the bot opens lane PRs" "$(yes_if grep -qiE 'bot (account )?opens lane PRs' <<< "$rule9")"
setup="$(awk '/^### Lane bot account/{on=1; print; next} on && /^##/{exit} on' "$ROOT/docs/agents/foreman.md")"
for step in 'noah-yaneel' '2FA' 'Write' 'fine-grained' 'scripts/lane token' 'scripts/lane token --check'; do
  check "AC6: foreman.md lane bot setup mentions '$step'" "$(yes_if grep -qF -- "$step" <<< "$setup")"
done
check "AC6: foreman.md setup step order: account, 2FA, invite, token, store, check" \
  "$(yes_if awk '/account/&&!a{a=NR} /2FA/&&!b{b=NR} /[Ii]nvite/&&!c{c=NR} /fine-grained/&&!d{d=NR} /`scripts\/lane token`/&&!e{e=NR} /--check/&&!f{f=NR} END{exit !(a&&a<=b&&b<=c&&c<=d&&d<=e&&e<=f)}' <<< "$setup")"

check "#119 AC5: foreman.md bot setup asks for a classic token with only the repo scope" \
  "$(yes_if grep -qiE 'classic.*token.*only the .?repo.? scope' <<< "$setup")"
check "#119 AC5: foreman.md bot setup says a fine-grained token works once the repos move to an organization" \
  "$(yes_if grep -qiE 'fine-grained.*organi[sz]ation' <<< "$setup")"

echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
