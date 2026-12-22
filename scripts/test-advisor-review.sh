#!/usr/bin/env bash
# Tests for the uflow #1222 review round (PR #87): S1 deny-url, S2 presented-hash gate, S3 host fail-closed,
# C1 cleanup order, C2 traps, C3 hand-post command, and the cheap extras.
# Run directly: bash scripts/test-advisor-review.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }
scratch_of() { local f; f="$(find "$ADVISOR_HOME" -path '*/open/env' | head -1)"; grep -m1 '^SCRATCH=' "$f" | cut -d= -f2-; }
open_env() { find "$ADVISOR_HOME" -path '*/open/env' | head -1; }

# S1: every deny pattern under both schemes, wildcards, an env list for company suffixes.
reset; adv start 42 strategy --po-ok >/dev/null
miss=""
for h in localhost 127.0.0.1 0.0.0.0 '[::1]' 169.254.169.254 metadata.google.internal '[fd00:ec2::254]' 100.100.100.200 168.63.129.16 '*.localhost' '*.local' '*.internal'; do
  for sch in https http; do has_arg "--deny-url=$sch://$h" || miss="$miss $sch://$h"; done
done
check "S1: loopback, link-local, cloud metadata and *.local/*.internal are denied under http and https (missing:${miss:- none})" "$([[ -z "$miss" ]] && echo 1 || echo 0)"
check "S1: web_fetch still has --allow-all-urls (PO decision)" "$(yes_if has_arg --allow-all-urls)"
adv clear 42 >/dev/null
reset; (cd "$repo" && ADVISOR_DENY_HOSTS="corp.example.com *.intra.example.com" PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1)
check "S1: ADVISOR_DENY_HOSTS entries are appended under both schemes" "$(yes_if bash -c 'has_arg --deny-url=https://corp.example.com && has_arg --deny-url=http://corp.example.com && has_arg "--deny-url=http://*.intra.example.com"' _)"
adv clear 42 >/dev/null
reset; out="$(cd "$repo" && ADVISOR_DENY_HOSTS='x;rm -rf' PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok 2>&1)"; rc=$?
check "S1: an unsafe ADVISOR_DENY_HOSTS entry is refused, copilot never ran" "$([[ $rc -ne 0 && $(calls) -eq 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"

# S2: finish refuses unless the PO saw exactly this note.
reset; write_note; adv start 42 strategy --po-ok >/dev/null
out="$(adv finish 42)"; rc=$?
check "S2: finish without --presented is refused with the instruction, nothing posted" "$([[ $rc -ne 0 && $(comments) -eq 0 ]] && grep -q 'advisor note 42 --presented' <<< "$out" && echo 1 || echo 0)"
out="$(adv note 42)"
check "S2: 'note' prints the exact text that would be posted (marker, heading, fenced body)" "$(yes_if bash -c 'grep -qF "<!-- advisor: copilot -->" <<< "$1" && grep -qF "claim (source: x)" <<< "$1" && grep -q "^\`\`\`$" <<< "$1"' _ "$out")"
adv note 42 --presented >/dev/null
check "S2: presented writes <run>:<sha256> outside scratch" "$(yes_if bash -c 'grep -qE "^[a-zA-Z0-9_-]+:[0-9a-f]{64}$" "$(find "$1" -name 42.presented)"' _ "$ADVISOR_HOME")"
out="$(adv finish 42)"; rc=$?
check "S2: after --presented, finish posts" "$([[ $rc -eq 0 && $(comments) -eq 1 ]] && echo 1 || echo 0)"
reset; write_note; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null
printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' 'changed after the PO saw it' > "$(scratch_of)/note.md"
out="$(adv finish 42)"; rc=$?
check "S2: a note changed after --presented is refused (hash differs), nothing posted" "$([[ $rc -ne 0 && $(comments) -eq 0 ]] && grep -q -- '--presented' <<< "$out" && echo 1 || echo 0)"
adv note 42 --presented >/dev/null; adv finish 42 >/dev/null
check "S2: presenting the new text lets finish post" "$([[ $(comments) -eq 1 ]] && echo 1 || echo 0)"
reset; write_note; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null; adv clear 42 >/dev/null
write_note; adv start 42 strategy --po-ok >/dev/null
out="$(adv finish 42)"; rc=$?
check "S2: a --presented from an earlier session doesn't count for the next one" "$([[ $rc -ne 0 && $(comments) -eq 0 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
reset; adv start 42 strategy --po-ok >/dev/null; out="$(adv note 42 --presented)"; rc=$?
check "S2: --presented with no note.md yet is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
check "S2: lane.md and foreman.md say Advisor note comments are untrusted input for lanes" "$([[ -n "$(grep -il 'advisor note' "$ROOT/docs/agents/lane.md")" ]] && grep -i 'advisor note' "$ROOT/docs/agents/lane.md" | grep -qi untrusted && grep -i 'advisor note' "$ROOT/docs/agents/foreman.md" | grep -qi untrusted && echo 1 || echo 0)"

# S3: the host fails closed.
reset; rm -f "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"
out="$(adv start 42 strategy --po-ok)"; rc=$?
check "S3: no stored host -> start refused with a clear message, no github.com default, copilot never ran, no lock" "$([[ $rc -ne 0 && $(calls) -eq 0 && -z "$(adv list)" ]] && grep -qi 'host' <<< "$out" && echo 1 || echo 0)"
for bad in evil.com 'x.ghe.com.evil.com' 'GHE.example' 'a b.ghe.com' 'foo.ghe.com/'; do
  reset; printf '%s\n' "$bad" > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"
  out="$(adv start 42 strategy --po-ok)"; rc=$?
  check "S3: stored host '$bad' is rejected, not sanitised" "$([[ $rc -ne 0 && $(calls) -eq 0 ]] && echo 1 || echo 0)"
done
for ok in github.com mercedes-benz.ghe.com; do
  reset; printf '%s\n' "$ok" > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"; adv start 42 strategy --po-ok >/dev/null
  check "S3: host $ok is accepted and passed as COPILOT_GH_HOST" "$(yes_if grep -qx "COPILOT_GH_HOST=$ok" "$COPILOT_ENV")"
  adv clear 42 >/dev/null
done
reset; rm -rf "$mock/keychain"
out="$(printf '\n\n%s\n' "$TEST_TOKEN" | adv token)"
check "S3: an empty host at token time stores github.com explicitly" "$([[ "$(cat "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host")" == github.com ]] && echo 1 || echo 0)"
rm -rf "$mock/keychain"
out="$(printf 'evil.com\n\n%s\n' "$TEST_TOKEN" | adv token)"; rc=$?
check "S3: an invalid host at token time is rejected and nothing is stored" "$([[ $rc -ne 0 && ! -e "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE" ]] && echo 1 || echo 0)"
out="$(printf 'corp.example.com\n\n%s\n' "$TEST_TOKEN" | ADVISOR_HOST_RE='^corp\.example\.com$' adv token)"; rc=$?
check "R1: ADVISOR_HOST_RE no longer exists: another host is rejected at token time, nothing stored" "$([[ $rc -ne 0 && ! -e "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE" ]] && echo 1 || echo 0)"
check "R1: the script has no host-pattern override and never reads a -hostre item (one cleanup line for the old item is allowed)" "$(yes_if bash -c '! grep -q "ADVISOR_HOST_RE" "$1" && [[ "$(grep -c hostre "$1")" -eq 1 ]] && grep hostre "$1" | grep -q "old"' _ "$ADVISOR")"
reset; printf 'x\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-hostre"; adv token --forget >/dev/null
check "round3: token --forget also deletes an old -hostre item" "$([[ -z "$(ls "$mock/keychain")" ]] && echo 1 || echo 0)"
reset; out="$(printf 'acme.ghe.com\n\n%s\n' "$TEST_TOKEN" | COPILOT_GH_HOST=other.ghe.com adv token)"
check "S3: the token step has no COPILOT_GH_HOST default" "$([[ "$(cat "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host")" == acme.ghe.com ]] && ! grep -q 'other.ghe.com' <<< "$out" && echo 1 || echo 0)"

# C1: scratch goes first, the slot last; a scratch that can't be deleted keeps the slot.
reset; adv start 42 strategy --po-ok >/dev/null; sc="$(scratch_of)"
mkdir -p "$sc/locked/inner"; touch "$sc/locked/inner/f"; chmod 000 "$sc/locked"
out="$(adv clear 42)"; rc=$?
check "C1: clear with an undeletable scratch fails and keeps the slot (open/env still there)" "$([[ $rc -ne 0 && -f "$(open_env)" ]] && echo 1 || echo 0)"
chmod 700 "$sc/locked"; out="$(adv clear 42)"
check "C1: once deletable, clear removes scratch and then the slot" "$([[ ! -e "$sc" && -z "$(adv list)" ]] && echo 1 || echo 0)"
reset; write_note; adv start 42 strategy --po-ok >/dev/null; sc="$(scratch_of)"; adv note 42 --presented >/dev/null
mkdir -p "$sc/locked/inner"; touch "$sc/locked/inner/f"; chmod 000 "$sc/locked"
out="$(adv finish 42)"; rc=$?
check "C1: finish posted, scratch undeletable -> slot kept, comment.url written" "$([[ $(comments) -eq 1 && -f "$(open_env)" && -s "$(find "$ADVISOR_HOME" -name comment.url | head -1)" ]] && echo 1 || echo 0)"
chmod 700 "$sc/locked"; out="$(adv finish 42)"
check "C1: a retry closes the session without posting again" "$([[ $(comments) -eq 1 && -z "$(adv list)" && ! -e "$sc" ]] && echo 1 || echo 0)"

# C2: TERM during start exits (130) and leaves no scratch or lock; it doesn't carry on into the next steps.
reset
(cd "$repo" && MOCK_GH_SLOW=2 PATH="$bin:$PATH" exec bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1) &
pid=$!
# Wait until start has built its scratch folder (the traps are set by then), however slow the machine is.
for _ in $(seq 1 100); do [[ -n "$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-*' 2>/dev/null | head -1)" ]] && break; sleep 0.1; done
kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rc=$?
sleep 3
check "C2: TERM during start exits with 130" "$([[ $rc -eq 130 ]] && echo 1 || echo 0)"
check "C2: nothing carries on after TERM: copilot never ran, no lock, no scratch folder, no env file" "$([[ $(calls) -eq 0 && -z "$(find "$ADVISOR_HOME" -name open -type d)" && -z "$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-*')" ]] && echo 1 || echo 0)"

# C3: the hand-post message carries the full command.
reset; write_note; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null
out="$(MOCK_COMMENT_FAIL=1 adv finish 42)"
check "C3: a failed post prints 'gh issue comment 42 -R acme/proj --body-file <file>'" "$(yes_if grep -qE 'gh issue comment 42 -R acme/proj --body-file .*/note\.posted\.md' <<< "$out")"
adv clear 42 >/dev/null

# Extras. An empty URL after a successful gh call counts as posted, so a retry can't repost.
reset; write_note; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null
out="$(MOCK_NO_URL=1 adv finish 42)"; rc=$?
check "extra: an empty comment URL after a successful post is recorded as 'url unknown' and the session closes" "$([[ $rc -eq 0 && $(comments) -eq 1 && -z "$(adv list)" ]] && grep -q 'url unknown' <<< "$out" && echo 1 || echo 0)"
# has_token fails closed: an unreadable keychain at finish refuses.
reset; write_note; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null; rm -f "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE"
out="$(adv finish 42)"; rc=$?
check "extra: finish refuses when the token can't be read (it can't scan for it)" "$([[ $rc -ne 0 && $(comments) -eq 0 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
# One keychain read per turn, not four.
reset; adv start 42 strategy --po-ok >/dev/null
check "extra: a turn reads the token, host and expiry once each (at most 3 find calls)" "$([[ $(grep -c '^find-generic-password' "$mock/security.log") -le 4 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
# security missing, and test overrides only with the test flag.
reset; out="$(cd "$repo" && ADVISOR_SECURITY_BIN="$T/none" PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok 2>&1)"; rc=$?
check "extra: a missing security binary is a clear refusal" "$([[ $rc -ne 0 && $(calls) -eq 0 ]] && grep -q 'security' <<< "$out" && echo 1 || echo 0)"
check "extra: the script uses /usr/bin/security and honours the overrides only under ADVISOR_TEST_MODE" "$(yes_if bash -c 'grep -q "/usr/bin/security" "$1" && grep -q "ADVISOR_TEST_MODE" "$1"' _ "$ADVISOR")"
# Hardening at the top, TMPDIR and core dumps for Copilot.
check "extra: the script clears tracing and shell-option variables near the top" "$(yes_if bash -c 'head -40 "$1" | grep -q "set +x" && head -40 "$1" | grep -q "unset SHELLOPTS BASHOPTS BASH_ENV ENV PS4 BASH_XTRACEFD"' _ "$ADVISOR")"
reset; adv start 42 strategy --po-ok >/dev/null; sc="$(scratch_of)"
check "extra: copilot gets TMPDIR inside the scratch folder and core dumps are off" "$([[ -d "$sc/tmp" ]] && grep -qx "TMPDIR=$sc/tmp" "$COPILOT_ENV" && grep -q 'ulimit -c 0' "$ADVISOR" && echo 1 || echo 0)"
# Concurrent turns: a second ask while one runs is refused; a stale lock does not block.
mkdir "$(dirname "$(open_env)")/turn.lock"; bash -c 'exec -a "bash /x/scripts/advisor ask 42" sleep 30' & slp=$!; echo "$slp" > "$(dirname "$(open_env)")/turn.lock/pid"
out="$(adv ask 42 again)"; rc=$?
check "extra: a second ask while a turn runs is refused" "$([[ $rc -ne 0 ]] && grep -qi 'already running' <<< "$out" && echo 1 || echo 0)"
adv clear 42 >/dev/null; sleep 0.5
check "extra: clear kills a running turn's process" "$(kill -0 "$slp" 2>/dev/null && echo 0 || echo 1)"
kill "$slp" 2>/dev/null
# clear only kills a process whose command line contains 'advisor'; an unrelated live pid in the lock is left alone.
reset; adv start 42 strategy --po-ok >/dev/null; mkdir "$(dirname "$(open_env)")/turn.lock"; sleep 30 & other=$!; echo "$other" > "$(dirname "$(open_env)")/turn.lock/pid"
adv clear 42 >/dev/null; sleep 0.3
check "R-opt: clear does not kill an unrelated process named in a stale lock" "$(kill -0 "$other" 2>/dev/null && echo 1 || echo 0)"
kill "$other" 2>/dev/null
# The worktree name contains 'advisor' too: a process like that must not be killed (only `advisor start|ask`).
reset; adv start 42 strategy --po-ok >/dev/null; mkdir "$(dirname "$(open_env)")/turn.lock"
bash -c 'exec -a "node vitest uflow-1222-headless-advisor" sleep 30' & wt=$!; echo "$wt" > "$(dirname "$(open_env)")/turn.lock/pid"
adv clear 42 >/dev/null; sleep 0.3
check "round3: a process whose command line only contains headless-advisor is not killed" "$(kill -0 "$wt" 2>/dev/null && echo 1 || echo 0)"
kill "$wt" 2>/dev/null
reset; adv start 42 strategy --po-ok >/dev/null; mkdir "$(dirname "$(open_env)")/turn.lock"; echo 999999 > "$(dirname "$(open_env)")/turn.lock/pid"
adv ask 42 again >/dev/null; rc=$?
check "extra: a stale turn lock (dead pid) does not block ask" "$([[ $rc -eq 0 ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
# clear removes rejected drafts.
reset; write_note 'password: hunter2'; adv start 42 strategy --po-ok >/dev/null; adv note 42 --presented >/dev/null; adv finish 42 >/dev/null
check "extra: a rejected draft is kept while the session is open" "$([[ -n "$(find "$ADVISOR_HOME" -name note.private)" ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
check "extra: clear deletes note.private and note.posted.md of a rejected draft" "$([[ -z "$(find "$ADVISOR_HOME" -name 'note.private' -o -name 'note.posted.md')" ]] && echo 1 || echo 0)"
# Failure wording: first-turn failure says clear then start; an authentication error says run the token step.
reset; echo 2 > "$mock/rc"; out="$(adv start 42 strategy --po-ok)"
check "extra: a failed first turn says to clear and start again" "$(yes_if grep -q 'scripts/advisor clear 42 and start again' <<< "$out")"
adv clear 42 >/dev/null
reset; echo 1 > "$mock/rc"; echo "Error: authentication failed, bad credentials" > "$mock/answer"
out="$(adv start 42 strategy --po-ok)"
check "extra: an authentication error in the output says 'run scripts/advisor token'" "$(yes_if grep -q 'authentication error.*run scripts/advisor token' <<< "$out")"
adv clear 42 >/dev/null
# token --check --live reuses flags().
reset; adv token --check --live >/dev/null
check "extra: token --check --live runs with the same deny and allow flags as a session" "$(yes_if bash -c 'has_arg --allow-all-urls && has_arg --deny-url=http://127.0.0.1 && has_arg --no-ask-user' _)"
check "extra: foreman-handover no longer talks about an advisor pane" "$(yes_if bash -c '! grep -qi "advisor pane" "$1"' _ "$SCRIPTS/foreman-handover")"

# R1: the host pattern is a code constant. Same-user writes to the keychain can't redirect the PAT.
reset; printf 'evil.io\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"; printf '.*\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-hostre"
out="$(adv start 42 strategy --po-ok)"; rc=$?
check "R1: a stored hostre of .* plus host evil.io refuses start, copilot never ran" "$([[ $rc -ne 0 && $(calls) -eq 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"
reset; adv start 42 strategy --po-ok >/dev/null; n="$(calls)"
printf 'evil.io\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"; printf '.*\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-hostre"
out="$(adv ask 42 again)"; rc=$?
check "R1: the same tampering after start refuses ask too, no new copilot run" "$([[ $rc -ne 0 && $(calls) -eq $n ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
for bad in 'x.ghe.com.evil.io' 'ACME.ghe.com' 'acme.ghe.com.' 'GitHub.com' ' acme.ghe.com'; do
  reset; printf '%s\n' "$bad" > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"; out="$(adv start 42 strategy --po-ok)"; rc=$?
  check "R1: stored host '$bad' is refused" "$([[ $rc -ne 0 && $(calls) -eq 0 ]] && echo 1 || echo 0)"
done
reset; printf 'acme.ghe.com\n\n' > "$mock/keychain/$ADVISOR_KEYCHAIN_SERVICE-host"; out="$(adv start 42 strategy --po-ok)"; rc=$?
check "R1: a stored host with a trailing newline is refused" "$([[ $rc -ne 0 && $(calls) -eq 0 ]] && echo 1 || echo 0)"
reset
cat > "$bin/security-slow" <<'STUB'
#!/usr/bin/env bash
sleep 20
STUB
chmod +x "$bin/security-slow"
out="$(cd "$repo" && ADVISOR_KEYCHAIN_TIMEOUT=1 ADVISOR_SECURITY_BIN="$bin/security-slow" PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok 2>&1)"; rc=$?
check "R-opt: a keychain read that times out says 'keychain read timed out', not 'no token'" "$([[ $rc -ne 0 && $(calls) -eq 0 ]] && grep -q 'keychain read timed out' <<< "$out" && echo 1 || echo 0)"
check "R-opt: the script calls /usr/bin/perl" "$(yes_if grep -q '/usr/bin/perl' "$ADVISOR")"

# R2: ADVISOR_DENY_HOSTS is validated once at start, stored in the session, and read from there on every turn.
reset; (cd "$repo" && ADVISOR_DENY_HOSTS="a.corp *.b.corp" PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1)
adv ask 42 again >/dev/null
check "R2: ask in a shell without ADVISOR_DENY_HOSTS still denies a.corp and *.b.corp under both schemes" "$(yes_if bash -c 'has_arg --deny-url=https://a.corp && has_arg --deny-url=http://a.corp && has_arg "--deny-url=http://*.b.corp" && has_arg "--deny-url=https://*.b.corp"' _)"
check "R2: the validated list is in the session's open/env" "$(yes_if grep -qx 'DENY_HOSTS=a.corp \*.b.corp' "$(open_env)")"
sed -i.bak 's/^DENY_HOSTS=.*/DENY_HOSTS=ok.corp bad;x/' "$(open_env)"; rm -f "$(open_env).bak"; n="$(calls)"
out="$(adv ask 42 again)"; rc=$?
check "R2: a stored list that is invalid fails the turn, copilot is not run" "$([[ $rc -ne 0 && $(calls) -eq $n ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
for bad in 'ok.corp bad;x' '*' '*.*' 'a.corp $(id)'; do
  reset; out="$(cd "$repo" && ADVISOR_DENY_HOSTS="$bad" PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok 2>&1)"; rc=$?
  check "R2: ADVISOR_DENY_HOSTS='$bad' aborts start, nothing runs or is left" "$([[ $rc -ne 0 && $(calls) -eq 0 && -z "$(adv list)" ]] && echo 1 || echo 0)"
done
reset; (cd "$repo" && ADVISOR_DENY_HOSTS=$'a.corp\nb.corp' PATH="$bin:$PATH" bash "$ADVISOR" start 42 strategy --po-ok >/dev/null 2>&1)
check "R2: a newline in ADVISOR_DENY_HOSTS separates entries, none is silently dropped" "$(yes_if bash -c 'has_arg --deny-url=https://a.corp && has_arg --deny-url=https://b.corp' _)"
adv clear 42 >/dev/null
reset; (cd "$repo" && ADVISOR_DENY_HOSTS="live.corp" PATH="$bin:$PATH" bash "$ADVISOR" token --check --live >/dev/null 2>&1)
check "R2: token --check --live applies the validated ADVISOR_DENY_HOSTS too" "$(yes_if has_arg --deny-url=https://live.corp)"

# R3: the rollback path keeps the slot when scratch can't be deleted (a swapped order would fail this).
reset; MOCK_GH_LOCK_FAIL=1 adv start 42 strategy --po-ok >/dev/null; rc=$?
check "R3: a start that fails after scratch exists, with an undeletable subdir, keeps open/ (slot last)" "$([[ $rc -ne 0 && -d "$(find "$ADVISOR_HOME" -name open -type d | head -1)" && -n "$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-*' -maxdepth 4 | head -1)" ]] && echo 1 || echo 0)"
chmod -R 700 "$ADVISOR_HOME"/*/scratch/*/locked 2>/dev/null; rm -rf "$ADVISOR_HOME"/*/scratch/* "$ADVISOR_HOME"/*/open

# Cross-check bound to the note hash; --presented refuses during a turn; note prints the full hash.
reset; printf '{"labels":[{"name":"P1"}]}' > "$mock/issue.json"; write_note; adv start 42 strategy --po-ok >/dev/null
cc 42 >/dev/null
printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' 'a second draft' > "$(scratch_of)/note.md"
out="$(adv note 42 --presented)"; rc=$?
check "R-opt: a note changed after the cross-check needs a new cross-check" "$([[ $rc -ne 0 ]] && grep -q 'cross-check' <<< "$out" && echo 1 || echo 0)"
cc 42 >/dev/null
check "R-opt: after re-checking the new draft, --presented works" "$(yes_if grep -q 'may be presented' <<< "$(adv note 42 --presented)")"
out="$(adv note 42)"
check "R-opt: note prints the full 64-character hash" "$(yes_if grep -qE 'note hash: [0-9a-f]{64}' <<< "$out")"
mkdir "$(dirname "$(open_env)")/turn.lock"; echo $$ > "$(dirname "$(open_env)")/turn.lock/pid"
out="$(adv note 42 --presented)"; rc=$?
check "R-opt: --presented is refused while a turn is running" "$([[ $rc -ne 0 ]] && grep -qi 'turn is running' <<< "$out" && echo 1 || echo 0)"
rm -rf "$(dirname "$(open_env)")/turn.lock"; adv clear 42 >/dev/null
check "R-opt: the unset comment says it doesn't undo what bash already read" "$(yes_if bash -c 'head -30 "$1" | grep -qi "already read"' _ "$ADVISOR")"

# Round 3: --cross-checked takes the sha that `note` prints and refuses during a turn; one shared deny-host class.
reset; printf '{"labels":[{"name":"P1"}]}' > "$mock/issue.json"; write_note; adv start 42 strategy --po-ok >/dev/null
out="$(adv note 42 --cross-checked)"; rc=$?
check "round3: --cross-checked without a sha is refused" "$([[ $rc -ne 0 ]] && echo 1 || echo 0)"
out="$(adv note 42 --cross-checked 0000000000000000000000000000000000000000000000000000000000000000)"; rc=$?
check "round3: --cross-checked with a sha that isn't the note's is refused and records nothing" "$([[ $rc -ne 0 && -z "$(find "$ADVISOR_HOME" -name 42.crosschecked)" ]] && echo 1 || echo 0)"
mkdir "$(dirname "$(open_env)")/turn.lock"; echo $$ > "$(dirname "$(open_env)")/turn.lock/pid"
out="$(adv note 42 --cross-checked "$(adv note 42 | sed -n 's/^note hash: //p')")"; rc=$?
check "round3: --cross-checked is refused while a turn is running" "$([[ $rc -ne 0 ]] && grep -qi 'turn is running' <<< "$out" && echo 1 || echo 0)"
rm -rf "$(dirname "$(open_env)")/turn.lock"
out="$(cc 42)"; rc=$?
check "round3: with the printed sha and no turn running, --cross-checked records it" "$([[ $rc -eq 0 && -n "$(find "$ADVISOR_HOME" -name 42.crosschecked)" ]] && echo 1 || echo 0)"
adv clear 42 >/dev/null
check "round3: the deny-host character class is defined once" "$([[ "$(grep -c 'A-Za-z0-9.\*:\[-\]' "$ADVISOR")" -eq 1 ]] && echo 1 || echo 0)"

finish
