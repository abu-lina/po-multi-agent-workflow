#!/usr/bin/env bash
# Tests for issue #67: lane start fast-forwards a checked-out main without leaving the
# index and working tree at the old commit; dirty and diverged checkouts still refuse.
# Run directly: bash scripts/test-lane-check-main-ff.sh

LANE_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lane.sh"
[[ -f "$LANE_SH" ]] || { echo "MISSING: $LANE_SH" >&2; exit 1; }

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }

local_dir="" origin_dir=""
trap 'rm -rf "$local_dir" "$origin_dir"' EXIT

# Clone with main checked out, then push a commit that changes a file and drop it
# locally, so local main is one commit behind origin/main with a real content diff.
make_behind_repo() {
  rm -rf "$local_dir" "$origin_dir"
  origin_dir="$(mktemp -d)"
  local_dir="$(mktemp -d)"
  git -c init.defaultBranch=main init -q --bare "$origin_dir"
  git clone -q "$origin_dir" "$local_dir" 2>/dev/null
  (
    cd "$local_dir" || exit 1
    git checkout -q -B main
    echo v1 > file.txt && git add file.txt && git commit -q -m one
    git push -q -u origin main
    echo v2 > file.txt && git commit -q -am two && git push -q origin main
    git reset -q --hard HEAD~1
  )
}

run_check() {
  (cd "$local_dir" && bash -c 'source "$1"; _lane_check_main' _ "$LANE_SH" 2>&1)
}

# AC1: clean main behind origin/main -> git status --short empty, files match origin/main
make_behind_repo
run_check >/dev/null; rc=$?
check "clean behind main: lane start check succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "clean behind main: git status --short is empty afterwards" \
  "$(yes_if [ -z "$(git -C "$local_dir" status --short)" ])"
check "clean behind main: working files match origin/main" \
  "$(yes_if [ "$(cat "$local_dir/file.txt")" = v2 ])"
check "clean behind main: HEAD equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse HEAD)" = "$(git -C "$local_dir" rev-parse origin/main)" ])"

# AC2: behind with uncommitted changes -> still refuses with a clear message
make_behind_repo
echo local-edit > "$local_dir/file.txt"
out="$(run_check)"; rc=$?
check "dirty behind main: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "dirty behind main: message names uncommitted changes" \
  "$(yes_if grep -q 'uncommitted changes in the main checkout' <<<"$out")"
check "dirty behind main: local edit kept" "$(yes_if [ "$(cat "$local_dir/file.txt")" = local-edit ])"

# AC3: diverged -> still refuses, main unchanged
make_behind_repo
(cd "$local_dir" && echo other > other.txt && git add other.txt && git commit -q -m local-only)
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "diverged main: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "diverged main: message says diverged" "$(yes_if grep -q 'diverged' <<<"$out")"
check "diverged main: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# Edge: checkout on another branch, main checked out nowhere -> main still fast-forwards
make_behind_repo
git -C "$local_dir" checkout -q -b other
run_check >/dev/null; rc=$?
check "main not checked out: succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "main not checked out: main equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$(git -C "$local_dir" rev-parse origin/main)" ])"

# Edge: checkout on another branch while main is checked out in a linked worktree ->
# refuses instead of moving main under that worktree's index and files
make_behind_repo
wt_dir="$(mktemp -d)/wt"
git -C "$local_dir" checkout -q -b other
git -C "$local_dir" worktree add -q "$wt_dir" main
out="$(run_check)"; rc=$?
check "main in linked worktree: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "main in linked worktree: worktree left clean" "$(yes_if [ -z "$(git -C "$wt_dir" status --short)" ])"
rm -rf "$(dirname "$wt_dir")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
