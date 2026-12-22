# shellcheck shell=bash
# Fixture for scripts/test-advisor-*.sh (uflow #1215). Source it; do not run it.
# The repo has no shared test helper (every test-lane-*.sh defines its own), so the stubs live here once.
# Each test gets a temp git repo, stub rex/gh/copilot on PATH and an isolated ADVISOR_HOME.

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
# A missing file must fail, not pass: negative checks go through this.
absent_in() { [[ -r "$2" ]] && ! grep -qE -e "$1" "$2"; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
repo="$T/repo"; bin="$T/bin"; mock="$T/mock"
mkdir -p "$repo" "$bin" "$mock"
git -c init.defaultBranch=main init -q "$repo"
echo readme > "$repo/README.md"
git -C "$repo" add README.md
git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m init
echo 'SECRET=abc' > "$repo/.env.local"   # untracked, like the real one

export ADVISOR_HOME="$T/home"
export REX_SESSION=ses1 REX_BLOCK=blk1
export REX_LOG="$mock/rex.log" GH_LOG="$mock/gh.log" COPILOT_ARGV="$mock/copilot.argv" COPILOT_ENV="$mock/copilot.env"
export MOCK_DIR="$mock"
export SECRET_CANARY=must-not-reach-copilot
: > "$REX_LOG"; : > "$GH_LOG"

# rex: log every call; split returns a block id and saves the pane command; block ls lists blk1 and blk9.
cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REX_LOG"
case "$1 ${2:-}" in
  "send "*) { find "$ADVISOR_HOME" -path '*/scratch/*' -mindepth 3 -maxdepth 3 2>/dev/null | wc -l; find "$ADVISOR_HOME" -name open -type d | wc -l; } | tr '\n' ' ' >> "$MOCK_DIR/state_at_send"; printf '\n' >> "$MOCK_DIR/state_at_send" ;;
  "split "*) [[ -n "${MOCK_SPLIT_FAIL:-}" ]] && exit 1; printf '%s' "${@: -1}" > "$MOCK_DIR/pane_cmd"; printf '{"block_ids":["blk9"]}\n' ;;
  "block ls") if [[ -n "${MOCK_PANE_GONE:-}" ]]; then printf '{"blocks":[{"block_id":"blk1"}]}\n'; else printf '{"blocks":[{"block_id":"blk1"},{"block_id":"blk9"}]}\n'; fi ;;
esac
exit 0
STUB
# gh: log every call. issue view returns $MOCK_DIR/issue.json; issue comment fails when MOCK_COMMENT_FAIL is set.
cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
[[ -n "${MOCK_GH_FAIL:-}" ]] && exit 1
[[ -n "${MOCK_GH_SLOW:-}" && "$*" == "issue view"* ]] && sleep "$MOCK_GH_SLOW"
case "$*" in
  "repo view"*) printf 'acme/proj\n' ;;
  "issue view"*"--jq"*) jq -r '[.labels[].name] | join(" ")' "$MOCK_DIR/issue.json" ;;
  "issue view"*) cat "$MOCK_DIR/issue.json" ;;
  "issue comment"*) [[ -n "${MOCK_COMMENT_FAIL:-}" ]] && exit 1
    cp "${@: -1}" "$MOCK_DIR/posted.md" ;;
esac
exit 0
STUB
# copilot: record argv and env, optionally write the advisor's note.
# It runs under env -i, so test variables are baked into the stub instead of read from the environment.
{ printf '#!/usr/bin/env bash\nCOPILOT_ARGV=%q COPILOT_ENV=%q MOCK_DIR=%q\n' "$COPILOT_ARGV" "$COPILOT_ENV" "$mock"
cat <<'STUB'
printf '%s\0' "$@" > "$COPILOT_ARGV"
env > "$COPILOT_ENV"
prev=""; for a in "$@"; do [[ "$prev" == --usage-output-file ]] && echo '{}' > "$a"; prev="$a"; done
[[ -f "$MOCK_DIR/note.md" ]] && cp "$MOCK_DIR/note.md" "$PWD/note.md"
[[ -f "$MOCK_DIR/rc" ]] && exit "$(cat "$MOCK_DIR/rc")"
exit 0
STUB
} > "$bin/copilot"
chmod +x "$bin/rex" "$bin/gh" "$bin/copilot"
printf '{"title":"t","body":"b","labels":[],"comments":[]}' > "$mock/issue.json"

adv() { (cd "$repo" && PATH="$bin:$PATH" bash "$ADVISOR" "$@" 2>&1); }
inrepo() { (cd "$repo" && PATH="$bin:$PATH" "$@" 2>&1); }
splits() { grep -c '^split ' "$REX_LOG" || true; }
comments() { grep -c '^issue comment' "$GH_LOG" || true; }
reset() {
  rm -rf "$ADVISOR_HOME" "$COPILOT_ARGV" "$COPILOT_ENV" "$mock/note.md" "$mock/pane_cmd" "$mock/posted.md" "$mock/state_at_send"
  : > "$REX_LOG"; : > "$GH_LOG"
  printf '{"title":"t","body":"b","labels":[],"comments":[]}' > "$mock/issue.json"
  rm -f "$mock/rc"
  unset MOCK_SPLIT_FAIL MOCK_PANE_GONE MOCK_GH_FAIL MOCK_GH_SLOW MOCK_COMMENT_FAIL
}
# Run the pane command exactly as Rex would (the last argument of rex split), with the stubs on PATH.
run_pane() { (PATH="$bin:$PATH" bash -c "$(cat "$mock/pane_cmd")" 2>&1); }
write_note() { printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' "${1:-claim (source: x)}" > "$mock/note.md"; }
argv() { tr '\0' '\n' < "$COPILOT_ARGV"; }
has_arg() { argv | grep -qxF -- "$1"; }
arg_after() { argv | grep -x -A1 -- "$1" | tail -1; }
export -f argv has_arg arg_after
