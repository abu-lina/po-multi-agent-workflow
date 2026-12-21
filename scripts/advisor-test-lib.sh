# shellcheck shell=bash
# Shared fixture for scripts/test-advisor-*.sh (uflow #1215). Source it; do not run it.
# Gives each test a temp git repo, stub rex/gh/copilot on PATH and an isolated ADVISOR_HOME.

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPTS/.." && pwd)"
ADVISOR="$SCRIPTS/advisor"

PASS=0
FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { if "$@"; then echo 1; else echo 0; fi; }
finish() { echo ""; echo "Results: $PASS passed, $FAIL failed"; [[ "$FAIL" == "0" ]] || exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
repo="$T/repo"; bin="$T/bin"; mock="$T/mock"
mkdir -p "$repo" "$bin" "$mock"
git -c init.defaultBranch=main init -q "$repo"
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

export ADVISOR_HOME="$T/home"
export REX_SESSION=ses1 REX_BLOCK=blk1
export REX_LOG="$mock/rex.log" GH_LOG="$mock/gh.log" COPILOT_ARGV="$mock/copilot.argv"
export MOCK_DIR="$mock"
: > "$REX_LOG"; : > "$GH_LOG"
printf '[]' > "$mock/comments.json"

# rex: log every call; split returns a block id; block ls lists blk1 and blk9 unless MOCK_PANE_GONE.
cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REX_LOG"
case "$1 ${2:-}" in
  "split "*|"split") [[ -n "${MOCK_SPLIT_FAIL:-}" ]] && exit 1; printf '%s' "${@: -1}" > "$MOCK_DIR/pane_cmd"; printf '{"block_ids":["blk9"]}\n' ;;
  "block ls") if [[ -n "${MOCK_PANE_GONE:-}" ]]; then printf '{"blocks":[{"block_id":"blk1"}]}\n'; else printf '{"blocks":[{"block_id":"blk1"},{"block_id":"blk9"}]}\n'; fi ;;
esac
exit 0
STUB
# gh: log every call; issue view prints the mock comments.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
[[ -n "${MOCK_GH_FAIL:-}" ]] && exit 1
case "$*" in
  "repo view"*) printf 'acme/proj\n' ;;
  "issue view "*"--json comments"*) printf '{"comments":%s}\n' "$(cat "$MOCK_DIR/comments.json")" ;;
esac
exit 0
STUB
# copilot: record argv NUL-separated; never a real session.
cat > "$bin/copilot" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$COPILOT_ARGV"
exit 0
STUB
chmod +x "$bin/rex" "$bin/gh" "$bin/copilot"

# Run a script from the fixture repo with the stubs first on PATH.
adv() { (cd "$repo" && PATH="$bin:$PATH" bash "$ADVISOR" "$@" 2>&1); }
inrepo() { (cd "$repo" && PATH="$bin:$PATH" "$@" 2>&1); }
rex_calls() { grep -c "^$1" "$REX_LOG" || true; }
splits() { rex_calls 'split'; }
# Reset all state between cases.
reset() { rm -rf "$ADVISOR_HOME"; : > "$REX_LOG"; : > "$GH_LOG"; rm -f "$COPILOT_ARGV"; printf '[]' > "$mock/comments.json"; unset MOCK_SPLIT_FAIL MOCK_PANE_GONE MOCK_GH_FAIL; }
# Run the pane command exactly as Rex would (the last argument of rex split), with the stubs on PATH.
run_pane() { (PATH="$bin:$PATH" bash -c "$(cat "$mock/pane_cmd")" 2>&1); }
argv() { tr '\0' '\n' < "$COPILOT_ARGV"; }
has_arg() { tr '\0' '\n' < "$COPILOT_ARGV" | grep -qxF -- "$1"; }
export -f argv has_arg
