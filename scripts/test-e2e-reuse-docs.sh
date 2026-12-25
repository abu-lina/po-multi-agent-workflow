#!/usr/bin/env bash
# Tests for #130: docs/agents must never advise reusing a dev server for E2E without the local-database condition.
# Run directly: bash scripts/test-e2e-reuse-docs.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }

# Prints each paragraph (blank-line separated) in the given files that names E2E_REUSE_SERVER=1 but not the word "local".
unguarded() {
  awk -v RS= -v ORS='\n---\n' 'index($0, "E2E_REUSE_SERVER=1") && !($0 ~ /(^|[^[:alnum:]_])[Ll]ocal([^[:alnum:]_]|$)/)' "$@"
}

lane=$ROOT/docs/agents/lane.md
check "AC1: lane.md blocks reuse unless the server is confirmed to use the local database" \
  "$(grep -qi 'never reuse' "$lane" && grep -qi 'local database' "$lane" && grep -qF 'blocked: dev port busy, server target not confirmed local' "$lane" && echo 1 || echo 0)"

check "AC2: every E2E_REUSE_SERVER paragraph in docs/agents carries the local condition" \
  "$(grep -rqF E2E_REUSE_SERVER "$ROOT/docs/agents" && [[ -z "$(unguarded "$ROOT"/docs/agents/*.md)" ]] && echo 1 || echo 0)"

# AC3: the checker itself flags a paragraph without "local" and passes one with it.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
printf 'Set `E2E_REUSE_SERVER=1` to reuse yours.\n' > "$tmp/bad.md"
printf 'Set `E2E_REUSE_SERVER=1` only for a local server.\n\nOther paragraph.\n' > "$tmp/good.md"
check "AC3: checker flags E2E_REUSE_SERVER=1 without the word local" "$([[ -n "$(unguarded "$tmp/bad.md")" ]] && echo 1 || echo 0)"
check "AC3: checker passes E2E_REUSE_SERVER=1 with the word local" "$([[ -z "$(unguarded "$tmp/good.md")" ]] && echo 1 || echo 0)"

echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
