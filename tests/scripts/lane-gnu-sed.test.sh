#!/usr/bin/env bash
# Tests for #128: lane start and reopen work with GNU sed; synced scripts never use BSD-only `sed -i ''`.
# Run directly: bash tests/scripts/lane-gnu-sed.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LANE="$ROOT/scripts/lane"
PASS=0; FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null 2>&1; then echo 1; else echo 0; fi; }

T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
bin="$T/bin"; repo="$T/repo"; origin="$T/origin.git"
mkdir -p "$bin"

git init -q --bare --initial-branch=main "$origin" 2>/dev/null || git -c init.defaultBranch=main init -q --bare "$origin"
git clone -q "$origin" "$repo" 2>/dev/null
git -C "$repo" checkout -q -b main 2>/dev/null
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$repo" push -q -u origin main
git -C "$repo" push -q origin main:refs/heads/fix/301-alpha

export REX_SESSION=ses1 REX_BLOCK=blk1

# GNU sed reads `-i ''` as in-place with no suffix, then '' as the script and the real script as a file.
REAL_SED="$(command -v sed)"
{ printf '#!/usr/bin/env bash\nREAL_SED=%q\n' "$REAL_SED"
cat <<'STUB'
prev=""
for a in "$@"; do
  if [[ "$prev" == -i && -z "$a" ]]; then echo "sed: can't read the script as a file: No such file or directory" >&2; exit 2; fi
  prev="$a"
done
exec "$REAL_SED" "$@"
STUB
} > "$bin/sed"
cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  split) printf '{"block_ids":["blk9"]}\n' ;;
  capture) printf '─────\n❯ \n' ;;
esac
exit 0
STUB
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "issue view") echo '{"labels":[{"name":"type:bugfix"},{"name":"area:infra"}]}' | jq -r "${@: -1}" ;;
  "pr view") echo OPEN ;;
esac
exit 0
STUB
cat > "$bin/claude" <<'STUB'
#!/usr/bin/env bash
echo '{"type":"result","subtype":"success","permission_denials":[]}'
echo "handoff: PR #1 ready for review" > .lane-signal
STUB
chmod +x "$bin"/*

lane() { (cd "$repo" && PATH="$bin:$PATH" bash "$LANE" "$@" 2>&1); }
wt="$repo/.worktrees/301-alpha"
env_get() { grep "^$1=" "$wt/.env.lane" 2>/dev/null | tail -1 | cut -d= -f2-; }
coords="$repo/.git/lane-coords/301-alpha"

# AC1: start, reopen and a background reopen succeed with GNU sed and write coords and .env.lane
out="$(lane start 301 alpha)"; rc=$?
check "AC1: lane start with GNU sed exits 0" "$(yes_if [ "$rc" -eq 0 ])"
[[ "$rc" -eq 0 ]] || echo "$out"
check "AC1: lane start with GNU sed writes the coordinates file" \
  "$(yes_if bash -c 'grep -qx REX_SESSION_ID=ses1 "$1" && grep -qx FOREMAN_BLOCK=blk1 "$1"' _ "$coords")"
check "AC1: lane start with GNU sed writes .env.lane coordinates and pane" \
  "$(yes_if bash -c '[[ $1 == ses1 && $2 == blk1 && $3 == blk9 ]]' _ "$(env_get REX_SESSION_ID)" "$(env_get FOREMAN_BLOCK)" "$(env_get LANE_BLOCK)")"

export REX_SESSION=ses2 REX_BLOCK=blk2
out="$(lane start 301)"; rc=$?
check "AC1: lane reopen with GNU sed exits 0" "$(yes_if [ "$rc" -eq 0 ])"
[[ "$rc" -eq 0 ]] || echo "$out"
check "AC1: lane reopen with GNU sed updates the coordinates file" \
  "$(yes_if bash -c 'grep -qx REX_SESSION_ID=ses2 "$1" && grep -qx FOREMAN_BLOCK=blk2 "$1"' _ "$coords")"
check "AC1: lane reopen with GNU sed leaves one coordinate pair in .env.lane" \
  "$(yes_if bash -c '[[ $(grep -c "^REX_SESSION_ID=" "$1") == 1 && $(grep -c "^FOREMAN_BLOCK=" "$1") == 1 ]] && grep -qx REX_SESSION_ID=ses2 "$1"' _ "$wt/.env.lane")"

out="$(lane start 301 --background)"; rc=$?
check "AC1: background reopen with GNU sed exits 0" "$(yes_if [ "$rc" -eq 0 ])"
[[ "$rc" -eq 0 ]] || echo "$out"
check "AC1: background reopen with GNU sed records one LANE_PID" \
  "$(yes_if bash -c '[[ $(grep -c "^LANE_PID=" "$1") == 1 ]] && grep -qE "^LANE_PID=[0-9]+$" "$1"' _ "$wt/.env.lane")"
check "AC1: no sed .bak file left in the worktree" "$(yes_if bash -c '! ls "$1"/*.bak "$1"/.*.bak' _ "$wt")"
# Let the detached runner finish before the temp dir goes.
pid="$(env_get LANE_PID)"; i=0
while [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && (( i < 50 )); do sleep 0.1; i=$((i + 1)); done

hits="$(cd "$ROOT" && grep -lE "sed -i ?(''|\"\")" scripts/* scripts/hooks/*.sh .claude/hooks/*.sh .claude/hooks/lib/*.sh 2>/dev/null)"
check "AC1: no synced script uses sed -i '' (found: ${hits:-none})" "$(yes_if [ -z "$hits" ])"

# AC2: no SC2015 in lane.sh at info level
if command -v shellcheck > /dev/null; then
  check "AC2: shellcheck -S info scripts/lane.sh reports no SC2015" \
    "$(yes_if bash -c '! shellcheck -S info "$1" | grep -q SC2015' _ "$ROOT/scripts/lane.sh")"
else
  echo "SKIP: AC2 needs shellcheck"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
