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

HOOK_PATH_RE='(\.claude/hooks|scripts/hooks)/[A-Za-z0-9._/-]+\.sh'

# A stub project: each hook script prints "ran:<path>" and exits $STUB_EXIT, so the output
# shows which copy ran and the exit code shows whether a guard's own deny passes through.
# A decoy repo with "decoy:" stubs stands in for "some other git repo as cwd", so no check
# ever runs from this checkout: a broken lookup must never run the real hooks (rex send, network).
stub_repo="$(mktemp -d)"
decoy_repo="$(mktemp -d)"
outside="$(mktemp -d)"
trap 'rm -rf "$stub_repo" "$decoy_repo" "$outside"' EXIT
git -C "$stub_repo" init -q
git -C "$decoy_repo" init -q
for path in $(grep -oE "$HOOK_PATH_RE" "$SETTINGS" | sort -u); do
  mkdir -p "$stub_repo/$(dirname "$path")" "$decoy_repo/$(dirname "$path")"
  printf 'echo "ran:%s"; exit "${STUB_EXIT:-0}"\n' "$path" > "$stub_repo/$path"
  printf 'echo "decoy:%s"\n' "$path" > "$decoy_repo/$path"
done
if git -C "$outside" rev-parse >/dev/null 2>&1; then
  echo "FAIL: precondition, $outside is inside a git repo"; exit 1
fi

# Runs one hook command the way Claude Code does: a shell, a cwd, an env. Sets out, err, code.
run_hook() { # <cwd> <project dir or empty for unset> <command>
  local errfile; errfile="$(mktemp)"
  out="$(cd "$1" && env -u CLAUDE_PROJECT_DIR ${2:+"CLAUDE_PROJECT_DIR=$2"} sh -c "$3" </dev/null 2>"$errfile")"; code=$?
  err="$(cat "$errfile")"; rm -f "$errfile"
}

# check <name> <condition result 0|1>; on failure, shows what the last run_hook saw.
check() {
  if [[ "$2" == 1 ]]; then pass "$1"; else fail "$1 (exit $code, out: ${out:0:200}, err: ${err:0:200})"; fi
}
stub_ran() { [[ -n "$script" && "$out" == *"ran:$script"* ]] && echo 1 || echo 0; }

n=0
while IFS= read -r entry; do
  n=$((n + 1))
  event="$(jq -r .event <<<"$entry")"
  command="$(jq -r .command <<<"$entry")"
  script="$(grep -oE "$HOOK_PATH_RE" <<<"$command" | head -n 1)"
  name="$event ${script:-<no script path>}"

  run_hook "$decoy_repo" "$stub_repo" "$command"
  check "AC1 $name resolves the repo from CLAUDE_PROJECT_DIR before the cwd's git repo" "$(stub_ran)"

  run_hook "$stub_repo" "" "$command"
  check "AC1 $name falls back to git when CLAUDE_PROJECT_DIR is unset" "$(stub_ran)"

  run_hook "$outside" "$stub_repo" "$command"
  check "AC3 $name runs from a non-git cwd with CLAUDE_PROJECT_DIR set" "$(stub_ran)"

  STUB_EXIT=2 run_hook "$outside" "$stub_repo" "$command"
  check "AC2 $name passes its script's own exit 2 through when the script is found" \
    "$([[ "$code" == 2 && "$(stub_ran)" == 1 ]] && echo 1 || echo 0)"

  run_hook "$outside" "" "$command"
  if [[ "$event" == PreToolUse ]]; then
    check "AC2 guard $name denies with a recovery hint when its script can't be found" \
      "$([[ "$code" == 2 && "$err" == *CLAUDE_PROJECT_DIR* ]] && echo 1 || echo 0)"
  else
    check "AC2 $name stays quiet when its script can't be found" \
      "$([[ "$code" == 0 && -z "$out" && -z "$err" ]] && echo 1 || echo 0)"
  fi
done < <(jq -c '.hooks | to_entries[] | .key as $event | .value[].hooks[] | {event: $event, command: .command}' "$SETTINGS")

if [[ "$n" -gt 0 ]]; then pass "settings.json has hook commands to test ($n)"; else fail "no hook commands found in $SETTINGS"; fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
