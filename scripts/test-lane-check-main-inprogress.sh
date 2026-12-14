#!/usr/bin/env bash
# Tests for issue #69: lane start refuses when a rebase or merge is in progress in the
# main checkout, names the operation and its abort command, and leaves the state alone.
# Run directly: bash scripts/test-lane-check-main-inprogress.sh

LANE_SH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lane.sh"
[[ -f "$LANE_SH" ]] || { echo "MISSING: $LANE_SH" >&2; exit 1; }

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }
setup_failed() { echo "SETUP FAILED: $1" >&2; exit 1; }

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

local_dir="" origin_dir=""
trap 'rm -rf "$local_dir" "$origin_dir"' EXIT

# Clone with main checked out and in sync with origin/main, two commits deep,
# plus a side branch with one empty commit.
make_repo() {
  rm -rf "$local_dir" "$origin_dir"
  origin_dir="$(mktemp -d)"
  local_dir="$(mktemp -d)"
  (
    set -e
    git -c init.defaultBranch=main init -q --bare "$origin_dir"
    git clone -q "$origin_dir" "$local_dir" 2>/dev/null
    cd "$local_dir"
    git checkout -q -B main
    echo v1 > file.txt && git add file.txt && git commit -q -m one
    echo v2 > file.txt && git commit -q -am two
    git push -q -u origin main
    git branch side && git checkout -q side
    git commit -q --allow-empty -m side
    git checkout -q main
  ) || setup_failed make_repo
}

run_check() {
  (cd "$local_dir" && bash -c 'source "$1"; _lane_check_main' _ "$LANE_SH" 2>&1)
}

git_dir() { git -C "$local_dir" rev-parse --absolute-git-dir; }

# AC: rebase in progress -> refuses, names rebase and `git rebase --abort`, state kept
make_repo
# --exec false stops the rebase after replaying the first commit, with a clean tree.
git -C "$local_dir" rebase -q --exec false HEAD~1 >/dev/null 2>&1
[[ -d "$(git_dir)/rebase-merge" ]] || setup_failed "rebase did not stop"
out="$(run_check)"; rc=$?
check "rebase in progress: lane start refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "rebase in progress: message names the rebase" "$(yes_if grep -qi 'rebase in progress' <<<"$out")"
check "rebase in progress: message says git rebase --abort" "$(yes_if grep -qF 'git rebase --abort' <<<"$out")"
check "rebase in progress: message warns what --abort discards" "$(yes_if grep -qF -- '--abort discards the conflict resolutions' <<<"$out")"
check "rebase in progress: rebase-merge/ left untouched" "$(yes_if test -f "$(git_dir)/rebase-merge/git-rebase-todo")"
check "rebase in progress: git still sees the rebase" "$(yes_if grep -q 'rebase in progress' <<<"$(git -C "$local_dir" status)")"

# AC: merge in progress -> refuses, names merge and `git merge --abort`, state kept
make_repo
git -C "$local_dir" merge -q --no-ff --no-commit side >/dev/null 2>&1
[[ -f "$(git_dir)/MERGE_HEAD" ]] || setup_failed "merge did not stop"
merge_head="$(cat "$(git_dir)/MERGE_HEAD")"
out="$(run_check)"; rc=$?
check "merge in progress: lane start refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "merge in progress: message names the merge" "$(yes_if grep -qi 'merge in progress' <<<"$out")"
check "merge in progress: message says git merge --abort" "$(yes_if grep -qF 'git merge --abort' <<<"$out")"
check "merge in progress: message warns what --abort discards" "$(yes_if grep -qF -- '--abort discards the conflict resolutions' <<<"$out")"
check "merge in progress: MERGE_HEAD left untouched" "$(yes_if [ "$(cat "$(git_dir)/MERGE_HEAD" 2>/dev/null)" == "$merge_head" ])"

# Guard: git am also uses rebase-apply/; the message must say git am --abort, not rebase
make_repo
(
  set -e
  cd "$local_dir"
  git format-patch -q -1 HEAD -o "$local_dir/.git/patches"
  echo v3 > file.txt && git commit -q -am conflicting
) || setup_failed "am setup"
git -C "$local_dir" am -q "$local_dir"/.git/patches/*.patch >/dev/null 2>&1
[[ -f "$(git_dir)/rebase-apply/applying" ]] || setup_failed "am did not stop"
out="$(run_check)"; rc=$?
check "am in progress: lane start refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "am in progress: message says git am --abort" "$(yes_if grep -qF 'git am --abort' <<<"$out")"
check "am in progress: message warns what --abort discards" "$(yes_if grep -qF -- '--abort discards the conflict resolutions' <<<"$out")"
check "am in progress: rebase-apply/ left untouched" "$(yes_if test -f "$(git_dir)/rebase-apply/applying")"

# AC: clean -> behaves as today (exit 0, no output)
make_repo
out="$(run_check)"; rc=$?
check "clean: lane start passes the check" "$(yes_if [ "$rc" -eq 0 ])"
check "clean: no output" "$(yes_if [ -z "$out" ])"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == 0 ]] || exit 1
