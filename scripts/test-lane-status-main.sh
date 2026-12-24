#!/usr/bin/env bash
# Tests for #94: `scripts/lane status` shows BEHIND <n>, CONFLICT or - against origin/main,
# without changing any worktree, branch or ref.
# Run directly: bash scripts/test-lane-status-main.sh

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPTS/.." && pwd)"
LANE="$SCRIPTS/lane"

PASS=0
FAIL=0
check() { if [[ "$2" == 1 ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); fi; }
yes_if() { if "$@" > /dev/null; then echo 1; else echo 0; fi; }

stub="$(mktemp -d)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"  # git worktree list prints the resolved /private path on macOS
trap 'rm -rf "$stub" "$tmp"' EXIT
printf '#!/usr/bin/env bash\nexit 1\n' > "$stub/gh"  # no PR for any branch
chmod +x "$stub/gh"

g() { git -c user.name=t -c user.email=t@t "$@"; }
commit_file() { printf '%s\n' "$3" > "$1/$2" && g -C "$1" add "$2" && g -C "$1" commit -q -m "$2: $3"; }

# origin (bare) <- seed clone pushes main; repo is the foreman checkout with lane worktrees.
origin="$tmp/origin.git"
seed="$tmp/seed"
repo="$tmp/repo"
git init -q --bare --initial-branch=main "$origin"
git clone -q "$origin" "$seed" 2>/dev/null
g -C "$seed" checkout -q -b main
commit_file "$seed" shared.txt base
g -C "$seed" push -q origin main
git clone -q "$origin" "$repo"

add_lane() { g -C "$repo" worktree add -q "$repo/.worktrees/$1" -b "feat/$1" origin/main 2>/dev/null; }
add_lane 1-uptodate
add_lane 2-behind
add_lane 3-conflict
commit_file "$repo/.worktrees/3-conflict" shared.txt lane-change

# main moves on: two commits, the second conflicts with lane 3.
commit_file "$seed" other.txt one
commit_file "$seed" shared.txt main-change
g -C "$seed" push -q origin main
g -C "$repo" fetch -q origin

status() { (cd "$repo" && PATH="$stub:$PATH" bash "$LANE" status 2>/dev/null); }
main_col() { status | grep -F "$repo/.worktrees/$1"$'\t' | awk -F'\t' '{print $7}'; }

check "header has a MAIN column" "$(yes_if grep -q $'\tMAIN$' <<< "$(status | head -1)")"

# AC1
check "AC1: lane missing origin/main commits shows BEHIND <n>" "$(yes_if [ "$(main_col 2-behind)" == "BEHIND 2" ])"
# AC2
check "AC2: lane whose trial merge of origin/main conflicts shows CONFLICT" "$(yes_if [ "$(main_col 3-conflict)" == "CONFLICT" ])"
# AC3: bring lane 1 up to date with origin/main
g -C "$repo/.worktrees/1-uptodate" merge -q --ff-only origin/main
check "AC3: up-to-date lane shows -" "$(yes_if [ "$(main_col 1-uptodate)" == "-" ])"

# AC4: status changes no worktree, branch or ref, and does not fetch.
commit_file "$seed" late.txt unfetched
g -C "$seed" push -q origin main
snapshot() {
  g -C "$repo" for-each-ref --format='%(refname) %(objectname)'
  g -C "$repo" worktree list --porcelain
  for wt in "$repo" "$repo"/.worktrees/*; do
    printf '%s\n' "$wt"
    g -C "$wt" status --porcelain --untracked-files=all
    g -C "$wt" rev-parse HEAD
  done
  for f in FETCH_HEAD MERGE_HEAD ORIG_HEAD AUTO_MERGE; do
    [[ -e "$repo/.git/$f" ]] && cksum "$repo/.git/$f"
  done
}
before="$(snapshot)"
status > /dev/null
after="$(snapshot)"
check "AC4: lane status leaves refs, worktrees and HEADs unchanged" "$(yes_if [ "$before" == "$after" ])"
check "AC4: lane status does not fetch (origin/main still misses the unfetched commit)" \
  "$(yes_if [ "$(main_col 2-behind)" == "BEHIND 2" ])"

# A trial merge that errors (unrelated history) must not read as a clean BEHIND.
g -C "$repo" worktree add -q --orphan -b feat/4-orphan "$repo/.worktrees/4-orphan" 2>/dev/null
commit_file "$repo/.worktrees/4-orphan" orphan.txt x
check "merge-tree error shows ?, not BEHIND" "$(yes_if [ "$(main_col 4-orphan)" == "?" ])"
# A detached worktree has no branch to compare, so it must not claim up to date.
g -C "$repo" worktree add -q --detach "$repo/.worktrees/5-detached" origin/main 2>/dev/null
check "detached worktree shows ?, not -" "$(yes_if [ "$(main_col 5-detached)" == "?" ])"

# Without an origin/main ref, status can't tell, so it must not claim up to date.
g -C "$repo" update-ref -d refs/remotes/origin/main
check "no origin/main ref shows ?, not -" "$(yes_if [ "$(main_col 2-behind)" == "?" ])"

# AC5
stage6() { awk '/^## Stage 6/,/^## Stage 7/' "$ROOT/docs/agents/foreman.md"; }
check "AC5: foreman.md Stage 6 says to read the MAIN column (BEHIND/CONFLICT) before rebasing" \
  "$(yes_if grep -qE 'MAIN.*(BEHIND|CONFLICT)|(BEHIND|CONFLICT).*MAIN' <<< "$(stage6)")"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
