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

# A copy of scripts/verify whose every `bash <file>` line runs a stub sleeping $1 seconds.
stub_root() { # dir seconds
  mkdir -p "$1/scripts"
  cp "$ROOT/scripts/verify" "$1/scripts/verify"
  grep -oE '^bash [^ ]+$' "$ROOT/scripts/verify" | cut -d' ' -f2 | while read -r f; do
    mkdir -p "$1/$(dirname "$f")"
    printf 'sleep %s\necho "ran %s"\n' "$2" "$f" > "$1/$f"
  done
}

# AC1: the verify command lane.md prescribes is the plain one the allowlist has as an exact rule
# (real Claude Code denies a redirect into the worktree even when a rule matches it).
check "AC1 lane.md prescribes no redirect for scripts/verify" \
  "$(grep -qE 'bash scripts/verify`? ?\(?(optionally )?`?[0-9&]?>' "$LANE" && echo 0 || echo 1)"
check "AC1 the allowlist has bash scripts/verify as an exact rule" \
  "$(grep -qF '"Bash(bash scripts/verify)"' "$ROOT/.claude/settings.json" && echo 1 || echo 0)"

# AC2: suites run in parallel, every one still runs, and a failure still fails verify.
stub_root "$T/ok" 2
n="$(grep -cE '^bash [^ ]+$' "$ROOT/scripts/verify")"
start=$(date +%s)
out="$(cd "$T/ok" && bash scripts/verify 2>&1)"; rc=$?
took=$(( $(date +%s) - start ))
check "AC2 verify passes when every suite passes (rc=$rc)" "$([[ $rc -eq 0 ]] && echo 1 || echo 0)"
check "AC2 suites run in parallel: $n suites of 2 s took ${took} s" "$([[ $took -lt 15 ]] && echo 1 || echo 0)"
missing=""
while read -r f; do
  [[ "$f" == scripts/lint-shell.sh || "$f" == scripts/check-synced-tests.sh ]] && continue
  printf '%s' "$out" | grep -qF "$f" || missing="$missing $f"
done < <(grep -oE '^bash [^ ]+$' "$ROOT/scripts/verify" | cut -d' ' -f2)
check "AC2 no test dropped: verify names every suite (missing:${missing:- none})" "$([[ -z "$missing" ]] && echo 1 || echo 0)"

stub_root "$T/bad" 0
victim="tests/scripts/strip-attribution.test.sh"
printf 'echo "boom from victim"\nexit 3\n' > "$T/bad/$victim"
out="$(cd "$T/bad" && bash scripts/verify 2>&1)"; rc=$?
check "AC2 a failing suite fails verify (rc=$rc)" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
check "AC2 the failing suite's output is shown" "$(printf '%s' "$out" | grep -qF 'boom from victim' && echo 1 || echo 0)"
check "AC2 the failing suite is named as failed" "$(printf '%s' "$out" | grep -E 'FAIL' | grep -qF "$victim" && echo 1 || echo 0)"
check "AC2 suites after the failing one still run" \
  "$(printf '%s' "$out" | grep -qF 'scripts/hooks/tests/tool-paths-gates.test.sh' && echo 1 || echo 0)"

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
