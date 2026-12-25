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
setup_failed() { echo "SETUP FAILED: $1" >&2; exit 1; }

# Independent of the machine's git config: fixed identity, no global or system config.
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

local_dir="" origin_dir="" wt_parent=""
trap 'rm -rf "$local_dir" "$origin_dir" "$wt_parent"' EXIT

# Clone with main checked out, then push a commit that changes a file and drop it
# locally, so local main is one commit behind origin/main with a real content diff.
# Commit one ignores secret.env; with "ignored" commit two force-adds it, with "rename"
# commit two renames a tracked a.txt to it.
make_behind_repo() {
  rm -rf "$local_dir" "$origin_dir"
  origin_dir="$(mktemp -d)"
  local_dir="$(mktemp -d)"
  (
    set -e
    git -c init.defaultBranch=main init -q --bare "$origin_dir"
    git clone -q "$origin_dir" "$local_dir" 2>/dev/null
    cd "$local_dir"
    git checkout -q -B main
    echo v1 > file.txt
    echo secret.env > .gitignore
    git add file.txt .gitignore
    [[ "${1:-}" == rename ]] && { echo upstream > a.txt; git add a.txt; }
    git commit -q -m one
    git push -q -u origin main
    echo v2 > file.txt
    [[ "${1:-}" == ignored ]] && { echo upstream > secret.env; git add -f secret.env; }
    [[ "${1:-}" == rename ]] && git mv -f a.txt secret.env
    git commit -q -am two && git push -q origin main
    git reset -q --hard HEAD~1
    [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]]
  ) || setup_failed "make_behind_repo $*"
}

run_check() {
  (cd "$local_dir" && bash -c 'source "$1"; _lane_check_main' _ "$LANE_SH" 2>&1)
}

origin_sha() { git -C "$local_dir" rev-parse refs/remotes/origin/main; }

# AC1: clean main behind origin/main -> git status --short empty, files match origin/main
make_behind_repo
run_check >/dev/null; rc=$?
check "clean behind main: lane start check succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "clean behind main: git status --short is empty afterwards" \
  "$(yes_if [ -z "$(git -C "$local_dir" status --short)" ])"
check "clean behind main: working files match origin/main" \
  "$(yes_if [ "$(cat "$local_dir/file.txt")" = v2 ])"
check "clean behind main: HEAD equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse HEAD)" = "$(origin_sha)" ])"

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
(cd "$local_dir" && echo other > other.txt && git add other.txt && git commit -q -m local-only) ||
  setup_failed "diverged commit"
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "diverged main: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "diverged main: message says diverged" "$(yes_if grep -q 'diverged' <<<"$out")"
check "diverged main: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# Edge: origin/main starts tracking a path that exists locally as an ignored file ->
# refuses, names the file, keeps its content and main
make_behind_repo ignored
echo local-secret > "$local_dir/secret.env"
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "ignored file clobber: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "ignored file clobber: message names the file" "$(yes_if grep -q 'secret.env' <<<"$out")"
check "ignored file clobber: local content kept" "$(yes_if [ "$(cat "$local_dir/secret.env")" = local-secret ])"
check "ignored file clobber: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# Edge: origin/main renames a tracked file onto a locally ignored path -> same refusal
make_behind_repo rename
echo local-secret > "$local_dir/secret.env"
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "ignored file clobber by rename: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "ignored file clobber by rename: local content kept" "$(yes_if [ "$(cat "$local_dir/secret.env")" = local-secret ])"
check "ignored file clobber by rename: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# Edge: the guard's git diff or check-ignore errors -> refuses (fails closed), main unchanged
stub_dir="$(mktemp -d)"
cat > "$stub_dir/git" <<EOF2
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == "\$FAIL_GIT_SUBCMD" ]] && { echo "fatal: stubbed \$a failure" >&2; exit 128; }; done
exec $(command -v git) "\$@"
EOF2
chmod +x "$stub_dir/git"
for sub in diff check-ignore; do
  make_behind_repo ignored
  before="$(git -C "$local_dir" rev-parse main)"
  out="$(PATH="$stub_dir:$PATH" FAIL_GIT_SUBCMD="$sub" run_check)"; rc=$?
  check "guard $sub error: refuses" "$(yes_if [ "$rc" -ne 0 ])"
  check "guard $sub error: message says the check failed" "$(yes_if grep -q 'could not check' <<<"$out")"
  check "guard $sub error: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"
done
rm -rf "$stub_dir"

# Edge: same commits but no local ignored file -> fast-forwards normally
make_behind_repo ignored
run_check >/dev/null; rc=$?
check "ignored path absent locally: succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "ignored path absent locally: file from origin/main present" \
  "$(yes_if [ "$(cat "$local_dir/secret.env")" = upstream ])"

# Edge: checkout on another branch, main checked out nowhere -> main still fast-forwards
make_behind_repo
git -C "$local_dir" checkout -q -b other || setup_failed "checkout other"
run_check >/dev/null; rc=$?
check "main not checked out: succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "main not checked out: main equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$(origin_sha)" ])"

# Edge: detached HEAD -> main fast-forwards, checkout untouched and clean
make_behind_repo
git -C "$local_dir" checkout -q --detach || setup_failed "detach HEAD"
head_before="$(git -C "$local_dir" rev-parse HEAD)"
run_check >/dev/null; rc=$?
check "detached HEAD: succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "detached HEAD: main equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$(origin_sha)" ])"
check "detached HEAD: HEAD unchanged and checkout clean" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse HEAD)" = "$head_before" ] && [ -z "$(git -C "$local_dir" status --short)" ])"

# Edge: checkout on another branch while main is checked out in a linked worktree ->
# refuses with a hint instead of moving main under that worktree's index and files
make_behind_repo
wt_parent="$(mktemp -d)"
git -C "$local_dir" checkout -q -b other || setup_failed "checkout other"
git -C "$local_dir" worktree add -q "$wt_parent/wt" main || setup_failed "worktree add"
out="$(run_check)"; rc=$?
check "main in linked worktree: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "main in linked worktree: message says main is checked out in another worktree" \
  "$(yes_if grep -q 'main is checked out in another worktree' <<<"$out")"
check "main in linked worktree: worktree left clean" \
  "$(yes_if [ -z "$(git -C "$wt_parent/wt" status --short)" ])"

# Moved from the retired tests/scripts/lane-check-main.test.sh (#73).
# Local main only ahead of origin/main -> refuses and asks to push, main unchanged
make_behind_repo
git -C "$local_dir" merge -q --ff-only origin/main || setup_failed "catch up main"
(cd "$local_dir" && git commit -q --allow-empty -m local-only) || setup_failed "local-only commit"
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "ahead main: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "ahead main: message asks to push" "$(yes_if grep -q 'push these commits' <<<"$out")"
check "ahead main: local main unchanged" "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# Behind main with a rebase in progress -> refuses before fast-forwarding (#70 keeps this)
make_behind_repo
mkdir "$(git -C "$local_dir" rev-parse --absolute-git-dir)/rebase-merge" || setup_failed "fake rebase-merge"
before="$(git -C "$local_dir" rev-parse main)"
out="$(run_check)"; rc=$?
check "rebase in progress, behind main: refuses" "$(yes_if [ "$rc" -ne 0 ])"
check "rebase in progress, behind main: message names the rebase" "$(yes_if grep -q 'rebase in progress' <<<"$out")"
check "rebase in progress, behind main: local main not fast-forwarded" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse main)" = "$before" ])"

# A lone stale REBASE_HEAD is not a rebase in progress for git, so #70 ignores it -> fast-forwards
make_behind_repo
touch "$(git -C "$local_dir" rev-parse --absolute-git-dir)/REBASE_HEAD" || setup_failed "stale REBASE_HEAD"
out="$(run_check)"; rc=$?
check "lone REBASE_HEAD: succeeds" "$(yes_if [ "$rc" -eq 0 ])"
check "lone REBASE_HEAD: says it fast-forwarded 1 commit" \
  "$(yes_if grep -q 'fast-forwarded local main by 1 commit(s)' <<<"$out")"
check "lone REBASE_HEAD: HEAD equals origin/main" \
  "$(yes_if [ "$(git -C "$local_dir" rev-parse HEAD)" = "$(origin_sha)" ])"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
