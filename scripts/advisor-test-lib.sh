# shellcheck shell=bash
# Fixture for scripts/test-advisor-*.sh (uflow #1215, #1222). Source it; do not run it.
# The repo has no shared test helper (every test-lane-*.sh defines its own), so the stubs live here once.
# Each test gets a temp git repo, stub rex/gh/copilot on PATH and an isolated ADVISOR_HOME.
# The advisor is headless (no pane): rex is only stubbed so a test can prove no pane opens.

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
# The script honours these only with ADVISOR_TEST_MODE=1; without it it uses /usr/bin/security and the real item.
export ADVISOR_TEST_MODE=1 ADVISOR_KEYCHAIN_SERVICE=test-po-advisor ADVISOR_SECURITY_BIN="$bin/security"
TEST_TOKEN=kc-test-token-xyz
export SECRET_CANARY=must-not-reach-copilot
: > "$REX_LOG"; : > "$GH_LOG"

# rex: log every call; split returns a block id and saves the pane command; block ls lists blk1 and blk9.
cat > "$bin/rex" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$REX_LOG"
case "$1 ${2:-}" in
  "split "*) printf '{"block_ids":["blk9"]}\n' ;;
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
  "issue view"*) if [[ -n "${MOCK_GH_LOCK_FAIL:-}" ]]; then   # a start that fails after scratch exists, with an undeletable subdir in it
      for d in "$ADVISOR_HOME"/*/scratch/*; do mkdir -p "$d/locked/inner"; touch "$d/locked/inner/f"; chmod 000 "$d/locked"; done; exit 1; fi
    cat "$MOCK_DIR/issue.json" ;;
  "issue comment"*) [[ -n "${MOCK_COMMENT_FAIL:-}" ]] && exit 1
    cp "${@: -1}" "$MOCK_DIR/posted.md"; [[ -n "${MOCK_NO_URL:-}" ]] || echo "https://github.com/acme/proj/issues/42#issuecomment-123" ;;
esac
exit 0
STUB
# copilot: headless stub. Records argv (last call, plus one file per call), env and cwd, keeps a tiny session
# store so --resume can be proven, optionally writes the advisor's note.
# It runs under env -i, so test variables are baked into the stub instead of read from the environment.
{ printf '#!/usr/bin/env bash\nCOPILOT_ARGV=%q COPILOT_ENV=%q MOCK_DIR=%q\n' "$COPILOT_ARGV" "$COPILOT_ENV" "$mock"
cat <<'STUB'
printf '%s\0' "$@" > "$COPILOT_ARGV"
env > "$COPILOT_ENV"
n=$(( $(cat "$MOCK_DIR/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$MOCK_DIR/calls"
cp "$COPILOT_ARGV" "$COPILOT_ARGV.$n"
sid=""; resume=""; prompt=""; prev=""
for a in "$@"; do
  case "$a" in --resume=*) resume="${a#--resume=}" ;; --prompt=*) prompt="${a#--prompt=}" ;; esac
  [[ "$prev" == --usage-output-file ]] && echo '{"premiumRequests":1}' > "$a"
  [[ "$prev" == --session-id ]] && sid="$a"
  prev="$a"
done
mkdir -p "$MOCK_DIR/sessions"
[[ -n "$sid" ]] && printf '%s\n' "${prompt//$'\n'/ }" > "$MOCK_DIR/sessions/$sid"
if [[ -n "$resume" ]]; then
  [[ -f "$MOCK_DIR/sessions/$resume" ]] || { echo "Error: session $resume not found" >&2; exit 1; }
  printf '%s\n' "${prompt//$'\n'/ }" >> "$MOCK_DIR/sessions/$resume"
  echo "stub answer, turns so far: $(wc -l < "$MOCK_DIR/sessions/$resume" | tr -d ' ')"
else
  echo "stub answer, turns so far: 1"
fi
[[ -f "$MOCK_DIR/answer" ]] && cat "$MOCK_DIR/answer"
[[ -f "$MOCK_DIR/denied" ]] && echo "Denied: $(cat "$MOCK_DIR/denied")" >&2
[[ -f "$MOCK_DIR/note.md" ]] && cp "$MOCK_DIR/note.md" "$PWD/note.md"
[[ -f "$MOCK_DIR/rc" ]] && exit "$(cat "$MOCK_DIR/rc")"
exit 0
STUB
} > "$bin/copilot"
# security: a keychain stand-in, one file per service under $MOCK_DIR/keychain. Tests never touch a real keychain.
# add-generic-password with no -w value reads the secret from stdin, like the TTY prompt of the real one.
cat > "$bin/security" <<'STUB'
#!/usr/bin/env bash
KC="$MOCK_DIR/keychain"; mkdir -p "$KC"
printf '%s\n' "$*" >> "$MOCK_DIR/security.log"
sub="$1"; shift; svc=""; wval=""; hasw=0
while [[ $# -gt 0 ]]; do
  case "$1" in -s) svc="$2"; shift ;; -a) shift ;; -w) hasw=1; if [[ $# -gt 1 && "$2" != -* ]]; then wval="$2"; shift; fi ;; esac
  shift
done
case "$sub" in
  find-generic-password) [[ -f "$KC/$svc" ]] || exit 44; cat "$KC/$svc" ;;
  add-generic-password) [[ -z "$wval" ]] && read -r wval; printf '%s\n' "$wval" > "$KC/$svc" ;;
  delete-generic-password) [[ -f "$KC/$svc" ]] || exit 44; rm -f "$KC/$svc" ;;
esac
exit 0
STUB
chmod +x "$bin/security" "$bin/rex" "$bin/gh" "$bin/copilot"
printf '{"title":"t","body":"b","labels":[],"comments":[]}' > "$mock/issue.json"

adv() { (cd "$repo" && PATH="$bin:$PATH" bash "$ADVISOR" "$@" 2>&1); }
inrepo() { (cd "$repo" && PATH="$bin:$PATH" "$@" 2>&1); }
splits() { grep -c '^split ' "$REX_LOG" || true; }
comments() { grep -c '^issue comment' "$GH_LOG" || true; }
reset() {
  rm -rf "$ADVISOR_HOME" "$COPILOT_ARGV" "$COPILOT_ARGV".* "$COPILOT_ENV" "$mock/note.md" "$mock/posted.md" "$mock/calls" "$mock/sessions" "$mock/answer" "$mock/denied"
  rm -rf "$mock/keychain" "$mock/security.log"; mkdir -p "$mock/keychain"; echo "$TEST_TOKEN" > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE"; echo acme.ghe.com > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"   # the one-time token step has happened
  : > "$REX_LOG"; : > "$GH_LOG"
  printf '{"title":"t","body":"b","labels":[],"comments":[]}' > "$mock/issue.json"
  rm -f "$mock/rc"
  unset MOCK_GH_LOCK_FAIL MOCK_NO_URL MOCK_PANE_GONE MOCK_GH_FAIL MOCK_GH_SLOW MOCK_COMMENT_FAIL
}
# The PO has seen the note (and the foreman cross-checked it if needed), then finish: the normal end of a session.
fin() { adv note "$1" --presented >/dev/null; adv finish "$1"; }
# Record a cross-check for the note as it is now (the sha comes from `note`, like the foreman does it).
cc() { adv note "$1" --cross-checked "$(adv note "$1" | sed -n 's/^note hash: //p')"; }
calls() { cat "$mock/calls" 2>/dev/null || echo 0; }
write_note() { printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' "${1:-claim (source: x)}" > "$mock/note.md"; }
argv() { tr '\0' '\n' < "$COPILOT_ARGV"; }
has_arg() { argv | grep -qxF -- "$1"; }
arg_after() { argv | grep -x -A1 -- "$1" | tail -1; }
export -f argv has_arg arg_after
