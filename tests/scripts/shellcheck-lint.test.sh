#!/usr/bin/env bash
# Tests for #110 and #128: synced shell scripts stay clean under shellcheck at info level, and verify enforces it.
# Run directly: bash tests/scripts/shellcheck-lint.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LINT="$ROOT/scripts/lint-shell.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { "$@" && echo 1 || echo 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
stub="$T/bin"; mkdir -p "$stub"
# Fake shellcheck: logs its args, exits with the code in $T/rc.
cat > "$stub/shellcheck" <<EOF
#!/bin/bash
printf '%s\n' "\$@" > "$T/args"
exit "\$(< "$T/rc")"
EOF
chmod +x "$stub/shellcheck"
# PATH holds only the stub dir (or nothing): /usr/bin has shellcheck on Linux. The script needs only builtins.
run_lint() { (cd "$ROOT" && PATH="$1" "$BASH" "$LINT" 2>&1); }

# AC1: no SC2174 in lane.sh (mode 700 is covered by the #96 AC9 tests in test-lane-background.sh)
if command -v shellcheck > /dev/null; then
  check "AC1: shellcheck scripts/lane.sh reports no SC2174" \
    "$(yes_if bash -c '! shellcheck -S warning "$1" | grep -q SC2174' _ "$ROOT/scripts/lane.sh")"
else
  echo "SKIP: AC1 needs shellcheck"
fi

# AC2: verify runs shellcheck at warning level on the synced scripts and hooks, fails on any warning
check "AC2: scripts/verify runs scripts/lint-shell.sh" \
  "$(yes_if grep -qx 'bash scripts/lint-shell.sh' "$ROOT/scripts/verify")"

echo 0 > "$T/rc"; rm -f "$T/args"
run_lint "$stub" > /dev/null; rc=$?
check "AC2: lint passes when shellcheck reports nothing" "$(yes_if [ "$rc" -eq 0 ])"
check "#128 AC3: lint runs shellcheck at info level" "$(yes_if bash -c 'grep -A1 -x -- -S "$1" | grep -qx info' _ "$T/args")"
check "#128 AC3: lint follows sourced files (-x)" "$(yes_if grep -qx -- -x "$T/args")"
missing=""
for f in scripts/lane.sh scripts/lane scripts/sync-workflow.sh "$ROOT"/scripts/hooks/*.sh "$ROOT"/.claude/hooks/*.sh; do
  f="${f#"$ROOT"/}"
  grep -qxF "$f" "$T/args" 2>/dev/null || missing="$missing $f"
done
check "AC2: lint checks every listed script and hook (missing:${missing:- none})" "$(yes_if [ -z "$missing" ])"

echo 1 > "$T/rc"
run_lint "$stub" > /dev/null; rc=$?
check "AC2: lint fails when shellcheck reports a warning" "$(yes_if [ "$rc" -ne 0 ])"

out="$(run_lint "$T/empty")"; rc=$?
check "AC2: lint skips without failing when shellcheck isn't installed" "$(yes_if [ "$rc" -eq 0 ])"
check "AC2: lint says shellcheck isn't installed" "$(yes_if grep -qi 'shellcheck not installed' <<< "$out")"

# AC3: the real shellcheck finds no warnings in those files today
if command -v shellcheck > /dev/null; then
  out="$(cd "$ROOT" && bash "$LINT" 2>&1)"; rc=$?
  check "#128 AC3: shellcheck reports no info-level findings in the listed files" "$(yes_if [ "$rc" -eq 0 ])"
  [[ "$rc" -eq 0 ]] || echo "$out"
else
  echo "SKIP: AC3 needs shellcheck"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
