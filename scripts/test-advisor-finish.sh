#!/usr/bin/env bash
# Tests for uflow #1215 end of session: the script validates and posts the note (AC5, AC6, AC7, AC8, AC15).
# Run directly: bash scripts/test-advisor-finish.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

foreman_msg() { grep '^send -s ses1 -b blk1 ' "$REX_LOG" | tail -1; }
# Start, let the stub advisor leave $mock/note.md (if any), run the pane, then count what happened.
session() { reset; "$@"; adv start 42 strategy --po-ok >/dev/null; run_pane >/dev/null; }

# AC5, AC6, AC7: a valid note is posted once, by the script, pinned to the repo.
session write_note
check "AC6: exactly one gh issue comment" "$([[ $(comments) -eq 1 ]] && echo 1 || echo 0)"
check "AC6: posted by the script with -R and --body-file note.md" "$(yes_if grep -qE '^issue comment 42 -R acme/proj --body-file .*/scratch/42-strategy/note\.posted\.md$' "$GH_LOG")"
check "AC6: no label, assignee, body or edit call" "$(yes_if absent_in '^(issue (edit|close)|label|api|pr )' "$GH_LOG")"
check "AC7: foreman pane gets 'handoff: advisor note posted on #42'" "$(yes_if grep -q '^send -s ses1 -b blk1 Advisor #42: handoff: advisor note posted on #42' "$REX_LOG")"
check "AC7: Enter is sent after the message" "$(yes_if grep -q '^send-key -s ses1 -b blk1 enter' "$REX_LOG")"
check "AC7: slot released, a new advisor can start" "$([[ -z "$(adv list)" ]] && adv start 43 research --po-ok >/dev/null && echo 1 || echo 0)"
check "AC7: pane command ends with _finish, so the pane closes" "$(yes_if grep -q '_finish [^ ]* "\$rc"$' "$mock/pane_cmd")"
check "AC15: message names model, effort and the usage file" "$(yes_if grep -qE 'model claude-fable-5.2, effort max, usage file /.*/usage.json' <<< "$(foreman_msg)")"
check "AC15: copilot is told where to write usage" "$([[ "$(session write_note; arg_after --usage-output-file)" == /*/usage.json ]] && echo 1 || echo 0)"

# Content check: a note with any of these is not posted and the foreman hears 'secret'.
secret_note() { write_note "$1"; }
for sample in '-----BEGIN OPENSSH PRIVATE KEY-----' 'token ghp_abcdefghijklmnopqrstuvwxyz0123456789' 'github_pat_11ABCDEFG0123456789abcdef' \
  'sk-abcdefghijklmnopqrstuvwx' 'xoxb-1234567890-abcdef' 'AKIAABCDEFGHIJKLMNOP' 'jwt eyJhbGciOiJIUzI1.eyJzdWIiOiIx' \
  'SUPABASE_SERVICE_KEY=abc123' 'export GH_TOKEN=abc' 'DB_PASSWORD = hunter2' "see $HOME/.ssh/id_ed25519"; do
  session secret_note "$sample"
  check "secret check: rejects '${sample:0:28}'" "$([[ $(comments) -eq 0 ]] && grep -q 'secret' <<< "$(foreman_msg)" && echo 1 || echo 0)"
done
session secret_note 'API keys are rotated monthly (opinion)'
check "secret check: ordinary prose about keys and tokens is posted" "$([[ $(comments) -eq 1 ]] && echo 1 || echo 0)"

# Sanitiser: images, raw <img> and @mentions never reach GitHub.
session secret_note $'![x](https://evil.example/?d=1) <IMG src=https://evil.example/a.png> ping @octocat and @org/team'
check "sanitise: image syntax stripped" "$(yes_if absent_in '!\[|evil\.example|<img' "$mock/posted.md")"
check "sanitise: @ is escaped so mentions don't notify" "$(yes_if absent_in '@[A-Za-z]' "$mock/posted.md")"
check "sanitise: marker and heading survive on lines 1-2" "$([[ "$(sed -n 1p "$mock/posted.md")" == '<!-- advisor: copilot -->' && "$(sed -n 2p "$mock/posted.md")" == 'Advisor note (Copilot, not reviewed)' ]] && echo 1 || echo 0)"

# AC8 and bad notes: nothing posted, the foreman hears 'turn ended, no signal yet'.
session true
check "AC8: no note -> no comment, 'turn ended, no signal yet'" "$([[ $(comments) -eq 0 ]] && grep -qF 'Advisor #42: turn ended, no signal yet (no valid note.md: missing' <<< "$(foreman_msg)" && echo 1 || echo 0)"
bad() { printf '%s\n' "$1" "$2" > "$mock/note.md"; }
session bad 'hello' 'Advisor note (Copilot, not reviewed)'
check "bad note: wrong first line -> not posted (marker)" "$([[ $(comments) -eq 0 ]] && grep -q 'marker' <<< "$(foreman_msg)" && echo 1 || echo 0)"
session bad '<!-- advisor: copilot -->' 'Advisor note'
check "bad note: wrong heading -> not posted (heading)" "$([[ $(comments) -eq 0 ]] && grep -q 'heading' <<< "$(foreman_msg)" && echo 1 || echo 0)"
long() { { printf '%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)'; seq 1 24; } > "$mock/note.md"; }
session long
check "bad note: 26 lines -> not posted (too-long)" "$([[ $(comments) -eq 0 ]] && grep -q 'too-long' <<< "$(foreman_msg)" && echo 1 || echo 0)"
link() { ln -s /etc/hosts "$mock/note.md"; }
session link
check "bad note: a symlink is not read or posted" "$([[ $(comments) -eq 0 ]] && echo 1 || echo 0)"
rm -f "$mock/note.md"
reset; write_note; adv start 42 strategy --po-ok >/dev/null; MOCK_COMMENT_FAIL=1 run_pane >/dev/null
check "post failure -> not a handoff, names note.md for a manual post" "$([[ $(comments) -eq 1 ]] && grep -q 'post it by hand' <<< "$(foreman_msg)" && ! grep -q 'handoff: advisor note' <<< "$(foreman_msg)" && echo 1 || echo 0)"
check "post failure -> slot still released" "$([[ -z "$(adv list)" ]] && echo 1 || echo 0)"

# Item 8: a rejected launch is reported as such, not as 'no signal'.
reset; adv start 42 strategy --po-ok >/dev/null; echo 2 > "$mock/rc"; run_pane >/dev/null
check "rejected model: copilot exit 2 with no note -> 'model rejected'" "$(yes_if grep -q 'copilot exited with status 2 and wrote no note, model rejected' <<< "$(foreman_msg)")"

# Hostile note text never reaches the foreman pane; the message is one short printable line.
reset; printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' $'rm -rf / \e[2J' > "$mock/note.md"
adv start 42 strategy --po-ok >/dev/null; run_pane >/dev/null
check "hostile note text isn't typed into the foreman pane" "$(yes_if absent_in 'rm -rf' "$REX_LOG")"
check "foreman message is one printable line under 300 chars" "$([[ "$(foreman_msg | awk 'length > 300 || /[^[:print:]]/ { bad = 1 } END { print bad + 0 }')" == 0 ]] && echo 1 || echo 0)"

finish
