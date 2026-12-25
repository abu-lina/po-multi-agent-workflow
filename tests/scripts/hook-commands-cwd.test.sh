#!/usr/bin/env bash
# #137: every hook command in .claude/settings.json must find its script from $CLAUDE_PROJECT_DIR
# first, even when the session cwd is outside the repo. PreToolUse guards fail closed when the
# script can't be found; every other hook stays quiet.
# Run directly: bash tests/scripts/hook-commands-cwd.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SETTINGS="$ROOT/.claude/settings.json"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# A stub project: each hook script prints "ran:<path>", so output shows which copy ran.
fake="$(mktemp -d)"
outside="$(mktemp -d)"
trap 'rm -rf "$fake" "$outside"' EXIT
git -C "$fake" init -q
for h in $(grep -oE '(\.claude/hooks|scripts/hooks)/[A-Za-z0-9._/-]+\.sh' "$SETTINGS" | sort -u); do
  mkdir -p "$fake/$(dirname "$h")"
  printf 'echo "ran:%s"\n' "$h" > "$fake/$h"
done
if git -C "$outside" rev-parse >/dev/null 2>&1; then
  echo "FAIL: precondition, $outside is inside a git repo"; exit 1
fi

# Runs one hook command the way Claude Code does: a shell, a cwd, an env. Sets out, err, code.
run_hook() { # <cwd> <project dir or empty for unset> <command>
  local e; e="$(mktemp)"
  if [[ -n "$2" ]]; then
    out="$(cd "$1" && CLAUDE_PROJECT_DIR="$2" sh -c "$3" </dev/null 2>"$e")"; code=$?
  else
    out="$(cd "$1" && env -u CLAUDE_PROJECT_DIR sh -c "$3" </dev/null 2>"$e")"; code=$?
  fi
  err="$(cat "$e")"; rm -f "$e"
}

n=0
while IFS= read -r entry; do
  n=$((n + 1))
  event="$(jq -r .e <<<"$entry")"
  cmd="$(jq -r .c <<<"$entry")"
  script="$(grep -oE '(\.claude/hooks|scripts/hooks)/[A-Za-z0-9._/-]+\.sh' <<<"$cmd" | head -n 1)"
  name="$event ${script:-<no script path>}"

  run_hook "$ROOT" "$fake" "$cmd"
  if [[ "$out" == *"ran:$script"* ]]; then
    pass "AC1 $name resolves the repo from CLAUDE_PROJECT_DIR before the cwd's git repo"
  else
    fail "AC1 $name resolves the repo from CLAUDE_PROJECT_DIR before the cwd's git repo (exit $code, out: ${out:0:200}, err: ${err:0:200})"
  fi

  run_hook "$fake" "" "$cmd"
  if [[ "$out" == *"ran:$script"* ]]; then
    pass "AC1 $name falls back to git when CLAUDE_PROJECT_DIR is unset"
  else
    fail "AC1 $name falls back to git when CLAUDE_PROJECT_DIR is unset (exit $code, err: ${err:0:200})"
  fi

  run_hook "$outside" "$fake" "$cmd"
  if [[ "$out" == *"ran:$script"* ]]; then
    pass "AC3 $name runs from a non-git cwd with CLAUDE_PROJECT_DIR set"
  else
    fail "AC3 $name runs from a non-git cwd with CLAUDE_PROJECT_DIR set (exit $code, err: ${err:0:200})"
  fi

  run_hook "$outside" "" "$cmd"
  if [[ "$event" == PreToolUse ]]; then
    if [[ "$code" == 2 && "$err" == *CLAUDE_PROJECT_DIR* ]]; then
      pass "AC2 guard $name denies with a recovery hint when its script can't be found"
    else
      fail "AC2 guard $name denies with a recovery hint when its script can't be found (exit $code, err: ${err:0:200})"
    fi
  else
    if [[ "$code" == 0 && -z "$out" && -z "$err" ]]; then
      pass "AC2 $name stays quiet when its script can't be found"
    else
      fail "AC2 $name stays quiet when its script can't be found (exit $code, out: ${out:0:200}, err: ${err:0:200})"
    fi
  fi
done < <(jq -c '.hooks | to_entries[] | .key as $e | .value[].hooks[] | {e: $e, c: .command}' "$SETTINGS")

if [[ "$n" -gt 0 ]]; then pass "settings.json has hook commands to test ($n)"; else fail "no hook commands found in $SETTINGS"; fi
if grep -qF 'tests/scripts/hook-commands-cwd.test.sh' "$ROOT/scripts/verify"; then
  pass "scripts/verify runs this test"
else
  fail "scripts/verify runs this test"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
