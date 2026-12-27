#!/usr/bin/env bash
# Tests for #164: a lane can finish scripts/verify as one allowed foreground call.
# Run directly: bash tests/scripts/verify-for-lanes.test.sh
set -uo pipefail
unset LANE_RUNNER

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LANE="$ROOT/docs/agents/lane.md"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

suite_files() { grep -oE '^bash [^ ]+$' "$ROOT/scripts/verify" | cut -d' ' -f2; }

# A copy of scripts/verify whose every `bash <file>` line runs a stub sleeping $1 seconds.
stub_root() { # dir seconds
  mkdir -p "$1/scripts"
  cp "$ROOT/scripts/verify" "$1/scripts/verify"
  suite_files | while read -r f; do
    mkdir -p "$1/$(dirname "$f")"
    printf 'sleep %s\necho "ran %s"\n' "$2" "$f" > "$1/$f"
  done
}

# AC1: the verify command lane.md prescribes is the plain one the allowlist has as an exact rule
# (real Claude Code denies a redirect into the worktree even when a rule matches it).
check "AC1 lane.md prescribes no redirect for scripts/verify" \
  "$(grep -qE 'bash scripts/verify`? ?\(?(optionally )?`?[0-9&]?>' "$LANE" && echo 0 || echo 1)"
# The allowlist rule itself is checked in scripts/test-lane-tdd-permissions.sh.

# AC2: suites run in parallel, every one still runs, and a failure still fails verify.
stub_root "$T/ok" 2
n="$(suite_files | wc -l | tr -d ' ')"
cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
[[ "$cpus" =~ ^[1-9][0-9]*$ ]] || cpus=1
bound=$(( (n + cpus - 1) / cpus * 2 * 2 + 10 )) # twice the time of one 2 s batch per CPU slot, plus slack
start=$(date +%s)
out="$(cd "$T/ok" && bash scripts/verify 2>&1)"; rc=$?
took=$(( $(date +%s) - start ))
check "AC2 verify passes when every suite passes (rc=$rc)" "$([[ $rc -eq 0 ]] && echo 1 || echo 0)"
check "AC2 suites run in parallel: $n suites of 2 s on $cpus CPUs took ${took} s (bound $bound s)" \
  "$([[ $took -lt $bound ]] && echo 1 || echo 0)"
missing=""
while read -r f; do
  [[ "$f" == scripts/lint-shell.sh || "$f" == scripts/check-synced-tests.sh ]] && continue
  printf '%s' "$out" | grep -qF "$f" || missing="$missing $f"
done < <(suite_files)
check "AC2 no test dropped: verify names every suite (missing:${missing:- none})" "$([[ -z "$missing" ]] && echo 1 || echo 0)"

stub_root "$T/bad" 0
victim="tests/scripts/strip-attribution.test.sh"
printf 'echo "boom from victim"\nexit 3\n' > "$T/bad/$victim"
out="$(cd "$T/bad" && bash scripts/verify 2>&1)"; rc=$?
check "AC2 a failing suite fails verify (rc=$rc)" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC2 the failing suite's output is shown" "$(printf '%s' "$out" | grep -qF 'boom from victim' && echo 1 || echo 0)"
check "AC2 the failing suite is named as failed" "$(printf '%s' "$out" | grep -E 'FAIL' | grep -qF "$victim" && echo 1 || echo 0)"
check "AC2 suites after the failing one still run" \
  "$(printf '%s' "$out" | grep -qF "ok   bash $(suite_files | tail -1)" && echo 1 || echo 0)"

# AC2: a hung suite fails on its own watchdog, its processes die, and the others report as they finish.
gone() { ! kill -0 "$(cat "$1" 2>/dev/null || echo 999999)" 2>/dev/null; }
stub_root "$T/hang" 0
hung="$(suite_files | sed -n 3p)" # first parallel suite, after lint and check-synced
printf 'sleep 60 &\necho $! > "%s"\nwait\n' "$T/hang.pid" > "$T/hang/$hung"
start=$(date +%s)
out="$(cd "$T/hang" && VERIFY_SUITE_TIMEOUT=3 bash scripts/verify 2>&1)"; rc=$?
took=$(( $(date +%s) - start ))
check "AC2 a hung suite fails verify (rc=$rc)" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC2 a hung suite is cut off by the watchdog (${took} s)" "$([[ $took -lt 30 ]] && echo 1 || echo 0)"
check "AC2 the hung suite is named as timed out" \
  "$(printf '%s' "$out" | grep -A1 "FAIL bash $hung" | grep -q 'timed out' && echo 1 || echo 0)"
check "AC2 the hung suite's child process is killed" "$(gone "$T/hang.pid" && echo 1 || echo 0)"
if [[ $cpus -gt 1 ]]; then
  check "AC2 suites report as they finish: a fast suite prints before the hung one" \
    "$(printf '%s\n' "$out" | grep -m1 -E '^(ok|FAIL) ' | grep -qvF "$hung" && echo 1 || echo 0)"
fi

# AC2: TERM to verify stops the suites still running.
stub_root "$T/term" 0
printf 'sleep 60 &\necho $! > "%s"\nwait\n' "$T/term.pid" > "$T/term/$hung"
(cd "$T/term" && exec bash scripts/verify > /dev/null 2>&1) &
vpid=$!
for _ in $(seq 50); do [[ -s "$T/term.pid" ]] && break; sleep 0.2; done
kill -TERM "$vpid"; wait "$vpid"; rc=$?
check "AC2 TERM fails verify (rc=$rc)" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
sleep 2 # the watchdog sends TERM, then KILL after 1 s
check "AC2 TERM to verify kills the running suite's processes" "$(gone "$T/term.pid" && echo 1 || echo 0)"

# AC3: lane.md tells the lane to run verify in the foreground, as one call, never in the background.
section4="$(sed -n '/^## 4\. Verify/,/^## 5\./p' "$LANE")"
check "AC3 step 4 says to run verify in the foreground" "$(printf '%s' "$section4" | grep -qi 'foreground' && echo 1 || echo 0)"
check "AC3 step 4 says one call" "$(printf '%s' "$section4" | grep -qiE 'one (Bash )?call' && echo 1 || echo 0)"
check "AC3 step 4 forbids a background task" "$(printf '%s' "$section4" | grep -qiE 'never.*background' && echo 1 || echo 0)"
check "AC3 step 4 forbids Monitor" "$(printf '%s' "$section4" | grep -qiE 'never.*Monitor|Monitor.*never|not.*Monitor' && echo 1 || echo 0)"
check "AC3 step 4 gives the Bash timeout to use (600000)" "$(printf '%s' "$section4" | grep -qF '600000' && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
