#!/usr/bin/env bash
# Tests for uflow #1215/#1222 end of session: `advisor finish` validates and posts the note (AC4, AC5, AC9, AC10).
# Run directly: bash scripts/test-advisor-finish.sh
# shellcheck source=scripts/advisor-test-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/advisor-test-lib.sh"
[[ -f "$ADVISOR" ]] || { echo "FAIL: scripts/advisor is missing"; exit 1; }

# `finish` prints its result to the foreman's shell; foreman_msg is that output from the last session().
foreman_msg() { printf '%s\n' "$FINISH_OUT"; }
# Start (the stub advisor leaves $mock/note.md, if any, in scratch), then finish, then count what happened.
session() { reset; "$@"; adv start 42 strategy --po-ok >/dev/null; FINISH_OUT="$(adv finish 42)"; }

# AC4: a valid note is posted once, by the script, pinned to the repo.
session write_note
check "AC4: exactly one gh issue comment" "$([[ $(comments) -eq 1 ]] && echo 1 || echo 0)"
check "AC4: posted by the script with -R and --body-file note.posted.md" "$(yes_if grep -qE '^issue comment 42 -R acme/proj --body-file .*/results/42-strategy-[0-9]+-[0-9]+/note\.posted\.md$' "$GH_LOG")"
check "AC4: no label, assignee, body or edit call" "$(yes_if absent_in '^(issue (edit|close)|label|api|pr )' "$GH_LOG")"
check "AC4: the foreman is told 'advisor note posted on #42' with the comment URL" "$(yes_if grep -q 'advisor note posted on #42.*issuecomment-123' <<< "$(foreman_msg)")"
check "AC4: slot released, a new advisor can start" "$([[ -z "$(adv list)" ]] && adv start 43 research --po-ok >/dev/null && echo 1 || echo 0)"
adv clear 43 >/dev/null
check "AC4: when finish returns, no scratch folder and no open lock remain" "$([[ -z "$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-*')" && -z "$(find "$ADVISOR_HOME" -name open -type d)" ]] && echo 1 || echo 0)"
check "AC10: message names model, effort and the usage files" "$(yes_if grep -qE 'model claude-fable-5.2, effort max, usage /.*/results/42-strategy-[0-9]+-[0-9]+/usage-' <<< "$(foreman_msg)")"
check "AC10: copilot is told where to write usage (one file per turn)" "$([[ "$(session write_note; arg_after --usage-output-file)" == /*/usage-1.json ]] && echo 1 || echo 0)"

# Content check on the text that is posted: each of these is refused, the foreman hears 'secret'.
secret_note() { write_note "$1"; }
for sample in '-----BEGIN OPENSSH PRIVATE KEY-----' 'token ghp_abcdefghijklmnopqrstuvwxyz0123456789' 'gho_abcdefghijklmnopqrstuvwxyz0123456789' \
  'github_pat_11ABCDEFG0123456789abcdef' 'sk-abcdefghijklmnopqrstuvwx' 'sk_'"live_abcdefghijklmnopqrstuvwx" 'sb_secret_abcdefghijkl' \
  'AIzaSyabcdefghijklmnopqrstuvwxyz' 'npm_abcdefghijklmnopqrstuvwxyz0123' 'xoxb-1234567890-abcdef' 'AKIAABCDEFGHIJKLMNOP' \
  'jwt eyJhbGciOiJIUzI1.eyJzdWIiOiIx' 'Authorization: Bearer abcdefghijklmnopqrstuvwx' \
  'SUPABASE_SERVICE_KEY=abc123' 'export GH_TOKEN=abc' 'DB_PASSWORD = hunter2' 'run: API_KEY=abc123 npm test' 'password: hunter2' \
  '{"token": "abcdef"}' '- API_KEY = foo' 'clone https://user:pass@host.example/x' 'x risk sk-abcdefghijklmnopqrstuvwx' 'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7VJTUt9Us8cKjMzEfYyjiWA4R4/M2bS1GB4t7NXp98C3SC6dVMvDuictGeurT8jNbvJZHtCSuYEvuNMoSfm76oqFvAp8Gy0iz5sxjZmSnXyCdPEovGhLa0VzMaQ8s' \
  "see $HOME/.ssh/id_ed25519" "path ends $HOME" "path $(printf '%s' "$HOME" | tr '[:lower:]' '[:upper:]')/x"; do
  session secret_note "$sample"
  check "secret check: rejects '${sample:0:28}'" "$([[ $(comments) -eq 0 ]] && grep -q 'secret' <<< "$(foreman_msg)" && echo 1 || echo 0)"
done
bytes() { { printf '%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)'; printf 'bad \xff byte\nghp_abcdefghijklmnopqrstuvwxyz0123456789\n'; } > "$mock/note.md"; }
session bytes
check "secret check: one invalid UTF-8 byte can't hide a token" "$([[ $(comments) -eq 0 ]] && grep -q 'secret' <<< "$(foreman_msg)" && echo 1 || echo 0)"
ctl() { write_note $'tok\x01en'; }
session ctl
check "secret check: control characters are refused" "$([[ $(comments) -eq 0 ]] && echo 1 || echo 0)"
# Realistic prose must post: token-like words inside ordinary words, URLs, file:line refs, talk about secrets.
for prose in 'risk-assessment-framework-for-growth is the plan (opinion)' 'Skills-based-hiring-and-task_manager_for-research-teams' \
  'See https://github.com/abu-lina/uflow/issues/1215#issuecomment-7917945496 and scripts/advisor:120, docs/agents/foreman.md:62' \
  'Passwords: rotate them quarterly. Tokens are short-lived; keys should live in a vault.' 'The `@/` alias maps to src; ask @maintainers (opinion)' \
  'API keys are rotated monthly (opinion); a key is not a token' 'The tokenizer.ts:42 and keys.md:7 files explain the password policy' \
  'Our JWT eyes-only policy; the Bearer scheme is what the API uses' 'NPM packages, AKIAs and xoxo emoji are not secrets'; do
  session secret_note "$prose"
  check "prose passes: '${prose:0:34}...'" "$([[ $(comments) -eq 1 ]] && echo 1 || echo 0)"
done

# End of session: the whole scratch folder (snapshot, issue) is deleted; results are kept.
reset; write_note; adv start 42 strategy --po-ok >/dev/null
sc3="$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-strategy-*' | head -1)"; echo x > "$sc3/extra.txt"
adv finish 42 >/dev/null
check "cleanup: scratch folder is gone after finish" "$([[ -n "$sc3" && ! -e "$sc3" ]] && echo 1 || echo 0)"
check "cleanup: usage file is kept under results" "$(yes_if bash -c 'find "$1" -path "*/results/42-strategy-*/usage-1.json" | grep -q .' _ "$ADVISOR_HOME")"
check "cleanup: no persistent Copilot home and no token file is left behind" "$([[ ! -e "$ADVISOR_HOME/copilot-home" && -z "$(find "$ADVISOR_HOME" -type f -name '*token*')" ]] && echo 1 || echo 0)"

# Posting: marker and heading stay on lines 1-2, the rest is in a code fence longer than any backtick run.
multi() { printf '%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' > "$mock/note.md"
  printf '![a\nb](https://evil.example/?d=1)\n![a][r]\n[r]: https://evil.example/x\n<img\nsrc=https://evil.example/a.png>\n<picture><source srcset="https://evil.example/s"></picture>\nping @octocat &#64;org/team\n```` four ticks ````\n' >> "$mock/note.md"; }
session multi
check "post: lines 1-2 are the marker and the heading" "$([[ "$(sed -n 1p "$mock/posted.md")" == '<!-- advisor: copilot -->' && "$(sed -n 2p "$mock/posted.md")" == 'Advisor note (Copilot, not reviewed)' ]] && echo 1 || echo 0)"
check "post: body sits in a fence longer than the longest backtick run (5 ticks)" "$([[ "$(sed -n 3p "$mock/posted.md")" == '`````' && "$(tail -1 "$mock/posted.md")" == '`````' ]] && echo 1 || echo 0)"
check "post: multi-line image, reference image, <img>, <picture> and mentions are all inside the fence, untouched" "$([[ "$(sed -n '4,$p' "$mock/posted.md" | sed '$d')" == "$(sed -n '3,$p' "$mock/note.md")" ]] && echo 1 || echo 0)"
session write_note
check "post: a plain note gets a 3-tick fence" "$([[ "$(sed -n 3p "$mock/posted.md")" == '```' ]] && echo 1 || echo 0)"
res="$(find "$ADVISOR_HOME" -type d -path '*/results/42-strategy-*' | head -1)"
check "post: the posted file is the checked copy (note.private, mode 600) and gh posts exactly it" \
  "$([[ -f "$res/note.private" && "$(stat -f %Lp "$res/note.posted.md" 2>/dev/null || stat -c %a "$res/note.posted.md")" == 600 ]] && cmp -s "$res/note.private" "$mock/note.md" && grep -q "body-file $res/note.posted.md\$" "$GH_LOG" && echo 1 || echo 0)"
check "post: nothing in the posted text matches the secret check (it is run on the final text)" "$(yes_if cmp -s "$res/note.posted.md" "$mock/posted.md")"

reset; adv start 42 strategy --po-ok >/dev/null
p1="$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-strategy-*' | head -1)"
adv clear 42 >/dev/null; sleep 1
adv start 42 strategy --po-ok >/dev/null
p2="$(find "$ADVISOR_HOME" -type d -path '*/scratch/42-strategy-*' | head -1)"
check "unique: a second run on the same issue and job gets a different scratch path" "$([[ -n "$p1" && -n "$p2" && "$p1" != "$p2" ]] && echo 1 || echo 0)"

# Bad notes: nothing posted, the foreman hears why, the slot stays open so the advisor can be asked to fix it.
session true
check "AC5: no note -> no comment, 'not posted (no valid note.md: missing'" "$([[ $(comments) -eq 0 ]] && grep -qF 'not posted (no valid note.md: missing' <<< "$(foreman_msg)" && echo 1 || echo 0)"
check "AC5: a refused note leaves the advisor open, so the foreman can ask for a fix" "$(yes_if grep -q 'advisor #42' <<< "$(adv list)")"
bad() { printf '%s\n' "$1" "$2" > "$mock/note.md"; }
session bad 'hello' 'Advisor note (Copilot, not reviewed)'
check "bad note: wrong first line -> not posted (marker)" "$([[ $(comments) -eq 0 ]] && grep -q 'marker' <<< "$(foreman_msg)" && echo 1 || echo 0)"
session bad '<!-- advisor: copilot -->' 'Advisor note'
check "bad note: wrong heading -> not posted (marker/heading check)" "$([[ $(comments) -eq 0 ]] && grep -q 'marker' <<< "$(foreman_msg)" && echo 1 || echo 0)"
long() { { printf '%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)'; seq 1 22; } > "$mock/note.md"; }
session long
check "86#10: 24 input lines would post as 26: refused (too-long)" "$([[ $(comments) -eq 0 ]] && grep -q 'too-long' <<< "$(foreman_msg)" && echo 1 || echo 0)"
fit() { { printf '%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)'; seq 1 21; } > "$mock/note.md"; }
session fit
check "86#10: 23 input lines post as exactly 25 lines including fences" "$([[ $(comments) -eq 1 && $(wc -l < "$mock/posted.md" | tr -d ' ') -eq 25 ]] && echo 1 || echo 0)"
check "86#10: the posted comment is never over 25 lines (checked on the final text)" "$(yes_if bash -c '[[ $(wc -l < "$1" | tr -d " ") -le 25 ]]' _ "$mock/posted.md")"

# NUL bytes: $(...) drops them on bash 4.4+, so these must be refused by an explicit check, on any bash.
nul1() { printf '<!-- advisor: copilot -->\0<img src="https://evil.example/x.png">\nAdvisor note (Copilot, not reviewed)\nbody\n' > "$mock/note.md"; }
nul2() { printf '<!-- advisor: copilot -->\nAdvisor note (Copilot, not reviewed)\0<img src="https://evil.example/x.png">\nbody\n' > "$mock/note.md"; }
nul3() { printf '<!-- advisor: copilot -->\nAdvisor note (Copilot, not reviewed)\nbody\0 more\n' > "$mock/note.md"; }
for n in nul1 nul2 nul3; do
  session "$n"
  check "NUL: $n is refused, nothing posted" "$([[ $(comments) -eq 0 ]] && grep -q 'no valid note.md: nul' <<< "$(foreman_msg)" && echo 1 || echo 0)"
done
link() { ln -s /etc/hosts "$mock/note.md"; }
session link
check "bad note: a symlink is not read or posted" "$([[ $(comments) -eq 0 ]] && echo 1 || echo 0)"
rm -f "$mock/note.md"
reset; write_note; adv start 42 strategy --po-ok >/dev/null; FINISH_OUT="$(MOCK_COMMENT_FAIL=1 adv finish 42)"; rc=$?
check "post failure -> not a success, says gh could not post, names the file to post by hand" "$([[ $(comments) -eq 1 ]] && grep -q 'post it by hand' <<< "$(foreman_msg)" && ! grep -q 'advisor note posted' <<< "$(foreman_msg)" && echo 1 || echo 0)"
check "post failure -> advisor stays open so finish can be retried" "$(yes_if grep -q 'advisor #42' <<< "$(adv list)")"

# A rejected launch is reported as such.
reset; echo 2 > "$mock/rc"; FINISH_OUT="$(adv start 42 strategy --po-ok)"
check "rejected model: copilot exit 2 -> 'check the model name' first" "$(yes_if grep -q "status 2.*check the model name 'claude-fable-5.2' first" <<< "$(foreman_msg)")"

# Hostile note text never reaches the foreman as a status line; finish prints no control characters.
reset; printf '%s\n%s\n%s\n' '<!-- advisor: copilot -->' 'Advisor note (Copilot, not reviewed)' $'rm -rf / \e[2J' > "$mock/note.md"
adv start 42 strategy --po-ok >/dev/null; FINISH_OUT="$(adv finish 42)"
check "hostile note text isn't echoed into the foreman's output" "$(yes_if absent_in 'rm -rf' <(foreman_msg))"
check "finish output has no control characters and no line over 400 chars" "$([[ "$(foreman_msg | awk 'length > 400 || /[^[:print:]]/ { bad = 1 } END { print bad + 0 }')" == 0 ]] && echo 1 || echo 0)"

finish
