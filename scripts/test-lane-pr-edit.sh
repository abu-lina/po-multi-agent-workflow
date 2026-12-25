#!/usr/bin/env bash
# Tests for #135: scripts/lane pr-edit edits only the current branch's PR title or body,
# refuses a body file outside the worktree and passes no other gh flag through.
# Run directly: bash scripts/test-lane-pr-edit.sh
LANE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lane"
PASS=0; FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null 2>&1; then echo 1; else echo 0; fi; }
not() { ! "$@"; }

T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/wt" "$T/outside"
git -C "$T/wt" init -q
echo body > "$T/wt/body.md"
echo secret > "$T/outside/secret.md"
ln -s "$T/outside/secret.md" "$T/wt/link.md"
export GH_LOG="$T/gh.log" MOCK_PR=145
# gh stand-in: logs every call; pr view prints $MOCK_PR, or fails when it's empty (no PR for the branch).
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
if [[ "$1 $2" == "pr view" ]]; then [[ -n "$MOCK_PR" ]] || exit 1; echo "$MOCK_PR"; fi
exit 0
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
run() { : > "$GH_LOG"; (cd "$T/wt" && "$LANE" pr-edit "$@"); }
edits() { grep '^pr edit' "$GH_LOG"; }

run --title 'fix(infra): x' > /dev/null 2>&1
check "title edits the current branch's PR" "$(yes_if grep -qx 'pr edit 145 --title=fix(infra): x' "$GH_LOG")"
check "the PR number comes from gh pr view --json number" "$(yes_if grep -q '^pr view --json number' "$GH_LOG")"

run --body-file body.md > /dev/null 2>&1
check "a body file inside the worktree is passed as an absolute path" \
  "$(yes_if grep -qx "pr edit 145 --body-file=$T/wt/body.md" "$GH_LOG")"

run --title '--base' > /dev/null 2>&1
check 'a title of "--base" stays a title' "$(yes_if grep -qx 'pr edit 145 --title=--base' "$GH_LOG")"

for args in '--title x "--base" main' '"--base" main' '--title x --repo o/r' '--title x -B main' \
  '--add-label ready' '--title' '' '--body-file ../outside/secret.md' "--body-file $T/outside/secret.md" \
  '--body-file link.md' '--body-file missing.md'; do
  eval "set -- $args"
  check "refused, gh pr edit not run: pr-edit $args" "$(yes_if not run "$@")"
  check "nothing edited: pr-edit $args" "$(yes_if not edits)"
done

MOCK_PR=''
check "no PR for the branch: refused" "$(yes_if not run --title x)"
check "no PR for the branch: nothing edited" "$(yes_if not edits)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == 0 ]] || exit 1
