#!/usr/bin/env bash
# Tests for .claude/hooks/{foreman-no-code-gate,ui-taste-gate}.sh with object and
# apply_patch (string) tool_input. Run: bash scripts/hooks/tests/tool-paths-gates.test.sh
set -uo pipefail
unset CLAUDE_PROJECT_DIR # the gates resolve the repo root from it first; tests use temp repos

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
foreman="$repo/.claude/hooks/foreman-no-code-gate.sh"
uitaste="$repo/.claude/hooks/ui-taste-gate.sh"

command -v jq >/dev/null || { echo "jq required"; exit 1; }

main="$(cd -P "$(mktemp -d)" && pwd -P)"   # non-worktree main checkout; resolve symlinks like git
lane="$(mktemp -d)/.worktrees/1-x"
mkdir -p "$lane"
git init -q "$main"
git init -q "$lane"
sentinel_for() { echo "$(git -C "$1" rev-parse --absolute-git-dir)/ui-taste-invoked"; }
trap 'rm -rf "$main" "$(dirname "$(dirname "$lane")")" "$(sentinel_for "$main")"' EXIT

pass=0 fail=0
OUT="" RC=0
run() { # gate dir json
  OUT="$(cd "$2" && printf '%s' "$3" | bash "$1" 2>&1)"; RC=$?
}
decision() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; echo "  rc=$RC out=${OUT:0:300}"; }
allow() { if [[ $RC -eq 0 && -z "$OUT" ]]; then ok; else bad "$1 (expected allow)"; fi; }
deny() { if [[ $RC -eq 0 && "$(decision)" == deny ]]; then ok; else bad "$1 (expected deny)"; fi; }
deny_reason() { # name substring
  if [[ $RC -eq 0 && "$(decision)" == deny && "$OUT" == *"$2"* ]]; then ok; else bad "$1 (expected deny with '$2')"; fi
}

obj() { jq -nc --arg k "$1" --arg v "$2" '{tool_name:"Write",tool_input:{($k):$v}}'; }
patch() { jq -nc --arg p "$1" '{tool_name:"apply_patch",tool_input:$p}'; }
nl=$'\n'
P() { printf '%s' "*** Begin Patch${nl}$1${nl}*** End Patch"; } # wrap body

# --- foreman gate: object inputs (existing behaviour) ---
run "$foreman" "$main" "$(obj file_path "$main/scripts/a.sh")"; allow "foreman obj file_path allowed"
run "$foreman" "$main" "$(obj file_path "$main/src/a.ts")"; deny_reason "foreman obj file_path forbidden" "Editing implementation files"
run "$foreman" "$main" "$(obj path "docs/agents/x.md")"; allow "foreman obj path allowed"
run "$foreman" "$main" "$(obj path "src/x.ts")"; deny_reason "foreman obj path forbidden" "Editing implementation files"
run "$foreman" "$main" '{"tool_name":"Write","tool_input":{"command":"ls"}}'; deny "foreman obj without path (#1091: deny)"
run "$foreman" "$lane" "$(obj file_path "src/a.ts")"; allow "foreman worktree short-circuit"
run "$foreman" "$lane" "$(patch 'garbage')"; allow "foreman worktree short-circuit even for string"

# --- foreman gate: apply_patch single file ---
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/new.sh
+echo hi')")"; allow "foreman Add allowed"
run "$foreman" "$main" "$(patch "$(P '*** Update File: src/app/page.tsx
@@
-a
+b')")"; deny_reason "foreman Update forbidden" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Delete File: src/old.ts')")"; deny_reason "foreman Delete forbidden" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Delete File: docs/agents/old.md')")"; allow "foreman Delete allowed"

# --- multi-file ---
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x
*** Update File: .claude/agents/b.md
@@
-a
+b
*** Delete File: AGENTS.md')")"; allow "foreman multi all allowed"
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x
*** Update File: src/bad.ts
@@
-a
+b')")"; deny_reason "foreman multi mixed (forbidden last)" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Update File: src/bad.ts
@@
-a
+b
*** Add File: scripts/a.sh
+x')")"; deny_reason "foreman multi mixed (forbidden first)" "Editing implementation files"

# --- moves ---
run "$foreman" "$main" "$(patch "$(P '*** Update File: scripts/a.sh
*** Move to: src/a.ts
@@
-a
+b')")"; deny_reason "foreman move allowed -> forbidden" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Update File: src/a.ts
*** Move to: scripts/a.sh
@@
-a
+b')")"; deny_reason "foreman move forbidden -> allowed" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Update File: scripts/a.sh
*** Move to: docs/agents/a.md
@@
-a
+b')")"; allow "foreman move within allowed"
run "$foreman" "$main" "$(patch "$(P '*** Move to: scripts/a.sh
@@
-a
+b')")"; deny_reason "foreman Move without Update" "Move"
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
*** Move to: scripts/b.sh
+x')")"; deny_reason "foreman Move after Add" "Move"

# --- spaces, absolute vs relative ---
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/my file name.sh
+x')")"; allow "foreman spaces allowed"
run "$foreman" "$main" "$(patch "$(P '*** Add File: src/my file.ts
+x')")"; deny_reason "foreman spaces forbidden" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P "*** Add File: $main/scripts/abs.sh
+x")")"; allow "foreman absolute allowed"
run "$foreman" "$main" "$(patch "$(P "*** Add File: $main/src/abs.ts
+x")")"; deny_reason "foreman absolute forbidden" "Editing implementation files"
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/../src/x.ts
+x')")"; deny_reason "foreman .. traversal" "Editing implementation files"

# --- explicit rejects (both gates) ---
for gate in "$foreman" "$uitaste"; do
  g="$(basename "$gate" .sh)"
  run "$gate" "$main" "$(patch '')"; deny_reason "$g empty string" "apply_patch"
  run "$gate" "$main" "$(patch 'hello')"; deny_reason "$g malformed" "apply_patch"
  run "$gate" "$main" "$(patch "*** Begin Patch${nl}*** Add File: scripts/a.sh${nl}+x")"; deny_reason "$g truncated" "apply_patch"
  run "$gate" "$main" "$(patch "$(P '')")"; deny_reason "$g no file headers" "apply_patch"
  run "$gate" "$main" "$(patch "$(P '*** Rename File: a')")"; deny_reason "$g unsupported header" "apply_patch"
  run "$gate" "$main" "$(patch "$(P '*** Add File: ')")"; deny_reason "$g empty path" "apply_patch"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":["a"]}'; deny_reason "$g array input" "tool_input"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":5}'; deny_reason "$g number input" "tool_input"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":null}'; deny_reason "$g null input" "tool_input"
  run "$gate" "$main" '{"tool_name":"Write"}'; deny_reason "$g missing input" "tool_input"
  run "$gate" "$main" 'not json'; deny_reason "$g invalid json" "tool_input"
done

# --- ui-taste gate ---
sent="$(sentinel_for "$main")"; rm -f "$sent"
run "$uitaste" "$main" "$(obj file_path "x/lane-brief-1.md")"; deny_reason "ui obj lane-brief no sentinel" "ui-taste must be invoked"
run "$uitaste" "$main" "$(obj file_path "x/readme.md")"; allow "ui obj other file"
run "$uitaste" "$main" "$(obj path "lane-brief.md")"; deny_reason "ui obj path lane-brief" "ui-taste must be invoked"
run "$uitaste" "$main" '{"tool_name":"Write","tool_input":{"command":"ls"}}'; allow "ui obj without path"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: docs/lane-brief-7.md
+x')")"; deny_reason "ui patch lane-brief no sentinel" "ui-taste must be invoked"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: src/a.ts
+x
*** Add File: my dir/lane-brief 2.md
+x')")"; deny_reason "ui patch lane-brief second file, spaces" "ui-taste must be invoked"
run "$uitaste" "$main" "$(patch "$(P '*** Update File: src/a.ts
*** Move to: docs/lane-brief-3.md
@@
-a
+b')")"; deny_reason "ui patch move destination lane-brief" "ui-taste must be invoked"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: src/a.ts
+x')")"; allow "ui patch no lane-brief"
touch "$sent"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: docs/lane-brief-7.md
+x')")"; allow "ui patch lane-brief with sentinel"
run "$uitaste" "$main" "$(obj file_path "lane-brief.md")"; allow "ui obj lane-brief with sentinel"
run "$uitaste" "$main" "$(patch 'hello')"; deny_reason "ui malformed denied even with sentinel" "apply_patch"
# sentinel lives in .git/, expires after 8 h; the old /tmp file no longer counts (#1098)
rm -f "$sent"
LB="$(obj file_path "lane-brief.md")"
run "$uitaste" "$main" "$LB"; deny_reason "ui deny hint names the .git sentinel path" "touch $sent"
n="$(basename "$main")"; old_sent="/tmp/.${n//[^a-zA-Z0-9_-]/}-ui-taste-invoked"; touch "$old_sent"
run "$uitaste" "$main" "$LB"; rm -f "$old_sent"; deny_reason "ui old /tmp sentinel is ignored" "ui-taste must be invoked"
touch -t 200001010000 "$sent"
run "$uitaste" "$main" "$LB"; deny_reason "ui sentinel older than 8 h is ignored" "ui-taste must be invoked"
touch "$sent"; run "$uitaste" "$main" "$LB"; allow "ui fresh sentinel allows"
# lane-brief write where the git dir cannot be found: deny, don't skip the check (ceiling: a repo above $TMPDIR must not count)
nogit="$(mktemp -d)"
GIT_CEILING_DIRECTORIES="$(dirname "$nogit")" run "$uitaste" "$nogit" "$LB"; deny_reason "ui lane-brief with no git dir is denied" "cannot locate the git directory"
run "$uitaste" "$nogit" "$(obj file_path "x/readme.md")"; allow "ui other file with no git dir still allowed"
rm -rf "$nogit"
# the deny hint is shell-quoted: a repo path with a space must not break the touch command
spaced="$(mktemp -d)/x y"; mkdir -p "$spaced"; git init -q "$spaced"
run "$uitaste" "$spaced" "$LB"; deny_reason "ui deny hint quotes a path with a space" 'x\\ y/.git/ui-taste-invoked'
rm -rf "$(dirname "$spaced")"

# --- review round (#1067): hardening ---
FD="Editing implementation files" UD="ui-taste must be invoked"
tab=$'\t'
rm -f "$sent"
# leading-dash and case-insensitive lane-brief names are still gated
run "$uitaste" "$main" "$(obj file_path "-n/lane-brief.md")"; deny_reason "ui obj leading-dash lane-brief" "$UD"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: -n/lane-brief.md
+x')")"; deny_reason "ui patch leading-dash lane-brief" "$UD"
run "$uitaste" "$main" "$(obj file_path "docs/Lane-Brief.md")"; deny_reason "ui obj mixed-case lane-brief" "$UD"
run "$uitaste" "$main" "$(obj file_path "docs/LANE-BRIEF-2.MD")"; deny_reason "ui obj upper-case lane-brief" "$UD"
run "$uitaste" "$main" "$(patch "$(P '*** Add File: docs/Lane-Brief.md
+x')")"; deny_reason "ui patch mixed-case lane-brief" "$UD"
run "$uitaste" "$main" "$(patch "$(P '*** Update File: src/a.ts
*** Move to: docs/Lane-Brief-3.md
@@
-a
+b')")"; deny_reason "ui patch move mixed-case lane-brief" "$UD"
run "$uitaste" "$main" "$(patch "$(P '*** Update File: src/a.ts
*** Move to: src/b.ts
@@
-a
+b')")"; allow "ui patch move to non-lane-brief"

for gate in "$foreman" "$uitaste"; do
  g="$(basename "$gate" .sh)"
  # whitespace around header paths is ambiguous: reject
  run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/lane-brief.md $nl+x")")"; deny_reason "$g trailing space path" "whitespace"
  run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/lane-brief.md${tab}${nl}+x")")"; deny_reason "$g trailing tab path" "whitespace"
  run "$gate" "$main" "$(patch "$(P "*** Add File:  scripts/a.sh${nl}+x")")"; deny_reason "$g leading space path" "whitespace"
  run "$gate" "$main" "$(patch "$(P "*** Update File: scripts/a.sh${nl}*** Move to: scripts/b.sh ${nl}@@${nl}-a${nl}+b")")"; deny_reason "$g move trailing space" "whitespace"
  run "$gate" "$main" "$(patch "$(P "*** Update File: scripts/a.sh${nl}*** Move to:  scripts/b.sh${nl}@@${nl}-a${nl}+b")")"; deny_reason "$g move leading space" "whitespace"
  # indented header lookalikes
  run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/a.sh${nl}+x${nl} *** Add File: src/x.ts")")"; deny_reason "$g indented Add header" "indented"
  run "$gate" "$main" "$(patch "$(P "*** Update File: scripts/a.sh${nl} *** Move to: src/x.ts")")"; deny_reason "$g indented Move header" "indented"
  run "$gate" "$main" "$(patch "$(P "${tab}*** Delete File: src/x.ts")")"; deny_reason "$g tab-indented header" "indented"
  # object path must be a single-line string
  run "$gate" "$main" '{"tool_name":"Write","tool_input":{"file_path":5}}'; deny_reason "$g file_path number" "string"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":{"file_path":["src/a.ts"]}}'; deny_reason "$g file_path array" "string"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":{"path":{"a":1}}}'; deny_reason "$g path object" "string"
  run "$gate" "$main" '{"tool_name":"Write","tool_input":{"file_path":false}}'; deny_reason "$g file_path false" "string"
  run "$gate" "$main" "$(obj file_path "scripts/a.sh${nl}src/x.ts")"; deny_reason "$g newline in path" "single-line"
  run "$gate" "$main" "$(obj file_path "scripts/a.sh${nl}")"; deny_reason "$g trailing newline in path" "single-line"
  # NUL byte
  run "$gate" "$main" "$(jq -nc '{tool_name:"apply_patch",tool_input:"*** Begin Patch\n*** Add File: scripts/a\u0000.sh\n+x\n*** End Patch"}')"; deny_reason "$g NUL byte" "NUL"
  # content after End Patch
  run "$gate" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x')${nl}*** Add File: src/x.ts")"; deny_reason "$g content after End Patch" "after"
done

# CRLF patches
crlf() { printf '%s' "$1" | sed 's/$/\r/'; }
run "$foreman" "$main" "$(patch "$(crlf "$(P '*** Add File: scripts/a.sh
+x')")")"; allow "foreman CRLF allowed path"
run "$foreman" "$main" "$(patch "$(crlf "$(P '*** Add File: src/a.ts
+x')")")"; deny_reason "foreman CRLF forbidden path" "$FD"
run "$uitaste" "$main" "$(patch "$(crlf "$(P '*** Add File: docs/lane-brief.md
+x')")")"; deny_reason "ui CRLF lane-brief" "$UD"

# End of File marker, '..' in Move target, leading-dash path
run "$foreman" "$main" "$(patch "$(P '*** Update File: scripts/a.sh
@@
-a
+b
*** End of File')")"; allow "foreman End of File marker"
run "$foreman" "$main" "$(patch "$(P '*** Update File: scripts/a.sh
*** Move to: scripts/../src/x.ts
@@
-a
+b')")"; deny_reason "foreman .. in Move target" "$FD"
run "$foreman" "$main" "$(patch "$(P '*** Add File: -x/a.ts
+x')")"; deny_reason "foreman leading-dash path forbidden" "$FD"
run "$foreman" "$main" "$(obj file_path "-x/a.ts")"; deny_reason "foreman obj leading-dash path forbidden" "$FD"

# --- review round 2 (#1067, 2026-12-14) ---
emsp=$'\xe2\x80\x83' nbsp=$'\xc2\xa0' nel=$'\xc2\x85' cr=$'\r'
for gate in "$foreman" "$uitaste"; do
  g="$(basename "$gate" .sh)"
  # Unicode-whitespace header lookalikes after an allowed header are denied by the line shape check
  for ws in "$emsp" "$nbsp" "$nel"; do
    run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/a.sh${nl}+x${nl}${ws}*** Add File: src/x.ts")")"; deny_reason "$g unicode-space lookalike $(printf '%s' "$ws" | od -An -tx1 | tr -d ' ')" "apply_patch"
  done
  run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/a.sh${nl}+x${nl}stray text")")"; deny_reason "$g stray non-patch line" "apply_patch"
  # lone CR inside a header line
  run "$gate" "$main" "$(patch "$(P "*** Add File: scripts/a${cr}.sh${nl}+x")")"; deny_reason "$g lone CR in header" "carriage return"
  run "$gate" "$main" "$(patch "$(P "*** Update File: scripts/a.sh${nl}*** Move to: scripts/b${cr}src/x.ts${nl}@@${nl}-a${nl}+b")")"; deny_reason "$g lone CR in Move" "carriage return"
done
# markdown context lines starting with a space and *** are ordinary patch content
run "$foreman" "$main" "$(patch "$(P '*** Update File: docs/agents/a.md
@@
 ***bold***
-a
+b')")"; allow "foreman markdown ***bold*** context line"
run "$foreman" "$main" "$(patch "$(P '*** Add File: docs/agents/a.md
+x

+y')")"; allow "foreman empty line inside patch"
run "$foreman" "$main" "$(patch "$(P '*** Update File: docs/agents/a.md
@@
 write *** Add File: <path> to add a file
-a
+b')")"; allow "foreman context line mentioning a header mid-line"

# --- caps (#1067 round 3): sized so the worst case stays far below the 10 s hook timeout,
# because a timeout counts as allow. jq --arg would hit ARG_MAX on big inputs, so build via stdin.
pj() { jq -Rsc '{tool_name:"apply_patch",tool_input:.}'; }
lines() { yes "$1" | head -n "$2"; }
ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }
fast() { # name max-ms gate json (bound: under the 10 s hook timeout, not a perf target; tight bounds flake on loaded runners)
  local s el; s=$(ms); run "$3" "$main" "$4"; el=$(($(ms) - s))
  if [[ $el -lt $2 ]]; then ok; else bad "$1 took ${el}ms (limit $2ms)"; fi
}
aa() { head -c "$1" /dev/zero | tr '\0' 'a'; }
under_cap() { if [[ ${#1} -lt 65536 ]]; then ok; else bad "$2: test input is ${#1} bytes, not under the 64 KB cap"; fi; }

# total input cap: 64 KB
J="$(printf '%s' "$(P "*** Add File: scripts/big.sh${nl}+$(aa 70000)")" | pj)"
run "$foreman" "$main" "$J"; deny_reason "foreman input over 64 KB" "split the patch"
run "$uitaste" "$main" "$(printf 'src/%s' "$(aa 70000)" | jq -Rsc '{tool_name:"Write",tool_input:{file_path:.}}')"; deny_reason "ui object input over 64 KB" "too large"
# the reviewer's timeout input: 250 headers with ~4082-char paths, allowed ones first, src/ last
J="$({ printf '*** Begin Patch\n'; for i in $(seq 249); do printf '*** Add File: docs/ai/%s%s\n+x\n' "$i" "$(aa 4070)"; done; printf '*** Add File: src/%s\n+x\n*** End Patch' "$(aa 4078)"; } | pj)"
fast "foreman 250 x 4082-char headers" 8000 "$foreman" "$J"; deny_reason "foreman 250 x 4082-char headers" "too large"
fast "ui 250 x 4082-char headers" 8000 "$uitaste" "$J"; deny_reason "ui 250 x 4082-char headers" "too large"

# per-path cap: 1024
run "$uitaste" "$main" "$(obj file_path "src/$(aa 1100)")"; deny_reason "ui obj 1100-char path" "too long"
run "$foreman" "$main" "$(patch "$(P "*** Add File: scripts/$(aa 1100)${nl}+x")")"; deny_reason "foreman patch 1100-char path" "too long"
run "$foreman" "$main" "$(patch "$(P "*** Update File: scripts/a${nl}*** Move to: scripts/$(aa 1100)")")"; deny_reason "foreman Move 1100-char path" "too long"
run "$foreman" "$main" "$(patch "$(P "*** Add File: scripts/$(aa 1016)${nl}+x")")"; allow "foreman patch 1024-char path"

# worst case under the caps: as many 1024-char header paths as fit in 64 KB, forbidden one last
J="$({ printf '*** Begin Patch\n'; for i in $(seq 10 70); do printf '*** Add File: docs/ai/%s%s\n' "$i" "$(aa 1014)"; done; printf '*** Add File: src/x.ts\n*** Add File: docs/lane-brief.md\n*** End Patch'; } | pj)"
under_cap "$J" "worst-case headers"
fast "foreman worst-case headers under caps" 8000 "$foreman" "$J"; deny_reason "foreman worst-case headers under caps" "$FD"
fast "ui worst-case headers under caps" 8000 "$uitaste" "$J"; deny_reason "ui worst-case headers under caps" "$UD"
J="$({ printf '*** Begin Patch\n'; for i in $(seq 10 39); do printf '*** Update File: docs/ai/%s%s\n*** Move to: docs/ai/m%s%s\n' "$i" "$(aa 1014)" "$i" "$(aa 1013)"; done; printf '*** End Patch'; } | pj)"
under_cap "$J" "worst-case moves"
fast "foreman worst-case Update+Move under caps" 8000 "$foreman" "$J"; allow "foreman worst-case Update+Move under caps"
# many short lines under the cap: body runs are collapsed before the bash loop
for spec in "empty::32000" "plus:+:21000" "ctx: x:16000"; do
  IFS=: read -r name l n <<<"$spec"
  J="$({ printf '*** Begin Patch\n*** Update File: scripts/a.md\n@@\n'; lines "$l" "$n"; printf '*** End Patch'; } | pj)"
  under_cap "$J" "$name lines"
  fast "foreman $n $name lines" 8000 "$foreman" "$J"; allow "foreman $n $name lines"
done
J="$({ printf '*** Begin Patch\n*** Update File: scripts/a.md\n'; lines '*** End of File' 3700; printf '*** End Patch'; } | pj)"
under_cap "$J" "End of File lines"
fast "foreman 3700 End of File lines" 8000 "$foreman" "$J"; allow "foreman 3700 End of File lines"
J="$({ printf '*** Begin Patch\n*** Add File: scripts/a.md\n'; lines '*x' 15000; printf '*** End Patch'; } | pj)"
fast "foreman 15k *x lines" 8000 "$foreman" "$J"; deny_reason "foreman 15k *x lines" "unsupported header"

# line cap (5000 after collapsing) and target cap (1000)
J="$({ printf '*** Begin Patch\n*** Update File: scripts/a.md\n'; for _ in $(seq 2600); do printf '+\n*** End of File\n'; done; printf '*** End Patch'; } | pj)"
under_cap "$J" "line cap"
run "$foreman" "$main" "$J"; deny_reason "foreman over 5000 lines" "too many lines after collapsing"
J="$({ printf '*** Begin Patch\n'; lines '*** Delete File: scripts/a' 1001; printf '*** End Patch'; } | pj)"
run "$foreman" "$main" "$J"; deny_reason "foreman 1001 targets" "too many file targets"
J="$({ printf '*** Begin Patch\n'; lines '*** Delete File: scripts/a' 1000; printf '*** End Patch'; } | pj)"
run "$foreman" "$main" "$J"; allow "foreman 1000 targets"

# a deny reason quoting a long line is truncated and still emitted
run "$uitaste" "$main" "$({ printf '*** Begin Patch\n*** Add File: lane-brief.md\n+x\nx'; aa 60000; printf '\n*** End Patch'; } | pj)"
deny_reason "ui deny reason with 60 KB line" "non-patch line"
# trailing newline(s) after End Patch are normal payloads; text after blank lines is still denied
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x')${nl}")"; allow "foreman patch ending in LF"
run "$foreman" "$main" "$(patch "$(crlf "$(P '*** Add File: scripts/a.sh
+x')")"$'\r\n')"; deny_reason "foreman patch ending in a stray CR line" "carriage return"
run "$foreman" "$main" "$(patch "$(crlf "$(P '*** Add File: scripts/a.sh
+x')")"$'\n')"; allow "foreman patch ending in CRLF"
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x')${nl}${nl}${nl}")"; allow "foreman patch ending in several LFs"
run "$foreman" "$main" "$(patch "$(P '*** Add File: scripts/a.sh
+x')${nl}${nl}*** Add File: src/x.ts")"; deny_reason "foreman header after blank lines past End Patch" "after"
# a body line between Update and Move still breaks adjacency after collapsing
run "$foreman" "$main" "$(patch "$(P '*** Update File: scripts/a.sh
@@
-a
*** Move to: scripts/b.sh')")"; deny_reason "foreman Move after hunk lines" "Move"

# mixed indents and Unicode whitespace around header paths, in UTF-8 and C locales
runc() { OUT="$(cd "$2" && printf '%s' "$3" | LC_ALL=C bash "$1" 2>&1)"; RC=$?; }
for r in run runc; do
  for gate in "$foreman" "$uitaste"; do
    g="$(basename "$gate" .sh) $r"
    run=$r
    $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/ok.md${nl}+hi${nl} ${tab}*** Add File: lane-brief.md${nl}+x")")"; deny_reason "$g space+tab indented header" "indented"
    $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/ok.md${nl}+hi${nl} ${emsp}*** Add File: lane-brief.md${nl}+x")")"; deny_reason "$g space+emsp indented header" "indented"
    for ws in "$emsp" "$nbsp" "$nel"; do
      wx="$(printf '%s' "$ws" | od -An -tx1 | tr -d ' ')"
      $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/lane-brief.md${ws}${nl}+x")")"; deny_reason "$g trailing $wx in path" "whitespace"
      $run "$gate" "$main" "$(patch "$(P "*** Add File: ${ws}docs/agents/lane-brief.md${nl}+x")")"; deny_reason "$g leading $wx in path" "whitespace"
      $run "$gate" "$main" "$(patch "$(P "*** Update File: docs/agents/a.md${nl}*** Move to: docs/agents/lane-brief.md${ws}${nl}@@${nl}-a${nl}+b")")"; deny_reason "$g Move trailing $wx" "whitespace"
    done
  done
done
for r in run runc; do
  for gate in "$foreman" "$uitaste"; do
    g="$(basename "$gate" .sh) $r"
    run=$r
    for ws in "$nbsp" "$nel"; do
      $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/ok.md${nl}+hi${nl} ${ws}*** Add File: lane-brief.md${nl}+x")")"; deny_reason "$g space+$(printf '%s' "$ws" | od -An -tx1 | tr -d ' ') indented header" "indented"
    done
    $run "$gate" "$main" "$(patch "$(P "*** Update File: docs/agents/ok.md${nl}@@${nl}   *** Move to: lane-brief.md")")"; deny_reason "$g spaces-only indented Move" "indented"
  done
done
# context lines that quote patch syntax (code, docs) are ordinary content
run "$foreman" "$main" "$(patch "$(P "*** Update File: docs/agents/a.md${nl}@@${nl}      '*** End Patch') seen_end=1 ;;${nl}    \"*** Add File: x\"${nl}  - *** Delete File: y${nl}-a${nl}+b")")"; allow "foreman quoted header in context lines"
run "$uitaste" "$main" "$(patch "$(P "*** Update File: docs/agents/a.md${nl}@@${nl}      '*** Add File: lane-brief.md'${nl}-a${nl}+b")")"; allow "ui quoted header in context line"

# every Rust char::is_whitespace character, before a header in three placements, is denied
# (a real parser trims all of them); CR first, by name, since round 3 missed it
rm -f "$sent"
ws_table=($'\x09' $'\x0a' $'\x0b' $'\x0c' $'\x0d' ' ' "${nel}" "${nbsp}" $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81'
  $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' $'\xe2\x80\x89'
  $'\xe2\x80\x8a' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' $'\xe3\x80\x80')
for r in run runc; do
  for gate in "$foreman" "$uitaste"; do
    g="$(basename "$gate" .sh) $r"; run=$r
    if [[ "$gate" == "$foreman" ]]; then target="src/evil.ts"; else target="docs/lane-brief.md"; fi
    for pre in " ${cr}" " ${tab}${cr}" "${tab}${cr}" "${cr} "; do
      $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/ok.md${nl}+x${nl}${pre}*** Add File: ${target}${nl}+boom")")"
      deny "$g CR lookalike $(printf '%s' "$pre" | od -An -tx1 | tr -d ' ')"
    done
    for c in "${ws_table[@]}"; do
      cx="$(printf '%s' "$c" | od -An -tx1 | tr -d ' ')"
      for pre in " $c" "$c " "$c$c"; do
        $run "$gate" "$main" "$(patch "$(P "*** Add File: docs/agents/ok.md${nl}+x${nl}${pre}*** Add File: ${target}${nl}+boom")")"
        deny "$g whitespace $cx lookalike ($(printf '%s' "$pre" | od -An -tx1 | tr -d ' '))"
      done
    done
  done
done

# C0 control characters (other than tab, CR, LF) are denied anywhere in a patch
for c in 01 08 0b 0c 1c 1d 1e 1f; do
  ch="$(printf '%b' "\\x$c")"
  run "$foreman" "$main" "$(patch "$(P "*** Add File: scripts/a.sh${nl}+a${ch}b")")"; deny_reason "foreman C0 0x$c in body" "control character"
  run "$uitaste" "$main" "$(patch "$(P "*** Add File: docs/a${ch}lane-brief.md${nl}+x")")"; deny_reason "ui C0 0x$c in header" "control character"
done
run "$foreman" "$main" "$(patch "$(P "*** Add File: scripts/a.sh${nl}+a${tab}b")")"; allow "foreman tab in body allowed"

run "$foreman" "$main" "$(patch "$(P '*** Add File: docs/agents/Übersicht.md
+x')")"; allow "foreman non-ASCII path still allowed"

# shared three-state helper in lib/tool-paths.sh
lib="$repo/.claude/hooks/lib/tool-paths.sh"
gate_rc() { OUT="$(printf '%s' "$1" | bash -c 'source "$1"; tool_paths_gate "$(cat)" "T GATE"; echo "paths=${TOOL_PATHS[*]}"' _ "$lib" 2>&1)"; RC=$?; }
gate_rc "$(obj file_path "scripts/a.sh")"
if [[ $RC -eq 0 && "$OUT" == "paths=scripts/a.sh" ]]; then ok; else bad "helper returns with paths"; fi
gate_rc '{"tool_name":"Write","tool_input":{"command":"ls"}}'; allow "helper exits allow for object without path"
gate_rc "$(patch 'hello')"; deny_reason "helper denies malformed with gate prefix" "T GATE: apply_patch"
for gate in "$foreman" "$uitaste"; do
  if grep -q 'tool_paths_gate ' "$gate" && ! grep -q 'rc -eq' "$gate"; then ok; else bad "$(basename "$gate") uses shared helper"; fi
done
# nocasematch is on only for the lane-brief loop: Lane-Brief.md is caught, and the shell state the
# gate leaves behind (seen by an EXIT trap in the same shell) is case-sensitive again
nc_run() { OUT="$(cd "$main" && printf '%s' "$1" | bash -c 'trap "shopt -q nocasematch && echo NOCASEMATCH-STILL-ON" EXIT; source "$1"' _ "$uitaste" 2>&1)"; RC=$?; }
rm -f "$sent"
nc_run "$(obj file_path "docs/Lane-Brief.md")"
if [[ "$(printf '%s' "$OUT" | grep -v NOCASEMATCH)" == *"$UD"* && "$OUT" != *NOCASEMATCH-STILL-ON* ]]; then ok; else bad "ui nocasematch: mixed case caught, reset after loop"; fi
nc_run "$(obj file_path "docs/readme.md")"
if [[ -z "$OUT" ]]; then ok; else bad "ui nocasematch reset on the early-exit path"; fi

# --- #1091: foreman gate covers every write tool, fails closed, resolves real paths ---
unset CLAUDE_PROJECT_DIR
tmpd="$(cd -P "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$main" "$(dirname "$(dirname "$lane")")" "$(sentinel_for "$main")" "$tmpd"' EXIT
mkdir -p "$main/src/app" "$main/docs/agents" "$main/scripts" "$main/.claude/hooks" "$main/.claude/agents" \
  "$main/.worktrees/1-x/src" "$tmpd/home/.claude/projects/p/memory" "$tmpd/norepo"
touch "$main/src/a.ts" "$main/package.json"
ln -s ../../src/a.ts "$main/docs/agents/link.ts"
ln -s ../src "$main/scripts/srclink"
ln -s ../src/new.ts "$main/scripts/dangling.ts"
home="$tmpd/home" mem="$tmpd/home/.claude/projects/p/memory"
runh() { OUT="$(cd "$2" && printf '%s' "$3" | HOME="$home" bash "$1" 2>&1)"; RC=$?; } # gate dir json, fake HOME
tj() { jq -nc --arg t "$1" --arg k "$2" --arg v "$3" '{tool_name:$t,tool_input:{($k):$v}}'; } # tool key value
bj() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
closed() { # name substring: fail-closed deny is exit 2 with the reason on stderr (works without jq)
  if [[ $RC -eq 2 && "$OUT" == *"$2"* ]]; then ok; else bad "$1 (expected exit 2 with '$2')"; fi
}
warned() { # name substring: fail-open allow with a visible warning
  if [[ $RC -eq 0 && "$(decision)" != deny && "$OUT" == *"$2"* ]]; then ok; else bad "$1 (expected allow with warning '$2')"; fi
}

# AC1: Write, Edit, MultiEdit, NotebookEdit on product code are denied with a message
for t in Write Edit MultiEdit; do
  run "$foreman" "$main" "$(tj "$t" file_path "$main/src/a.ts")"; deny_reason "AC1 foreman $t src" "$FD"
done
run "$foreman" "$main" "$(tj NotebookEdit notebook_path "$main/src/n.ipynb")"; deny_reason "AC1 foreman NotebookEdit src" "$FD"
run "$foreman" "$main" "$(tj NotebookEdit notebook_path "$main/docs/agents/n.ipynb")"; allow "AC1 foreman NotebookEdit docs/agents"
run "$foreman" "$main" "$(tj MultiEdit file_path "$main/scripts/a.sh")"; allow "AC1 foreman MultiEdit scripts"

# AC2: Bash writes into product code, hooks, settings, .worktrees/ are denied; normal foreman Bash works
for c in 'echo x > src/a.ts' 'echo x >>src/a.ts' "echo x >$main/src/a.ts" 'printf x | tee -a src/a.ts' \
  "sed -i '' s/a/b/ src/a.ts" 'perl -pi -e s/a/b/ src/a.ts' 'cp /tmp/x src/new.ts' 'mv scripts/a.sh src/b.ts' \
  'rm -f src/a.ts' 'git apply /tmp/p.patch' 'echo x > .claude/hooks/foreman-no-code-gate.sh' \
  'cat /tmp/s > .claude/settings.json' 'echo x > .claude/settings.local.json' 'echo x > .worktrees/1-x/src/a.ts' \
  'cd src && echo x > a.ts' 'echo x > package.json' 'true; echo x 2> src/a.ts' 'echo "x" > "src/a.ts"' \
  'ls; echo x &> src/a.ts'; do
  run "$foreman" "$main" "$(bj "$c")"; deny_reason "AC2 foreman Bash deny: $c" "FOREMAN GATE"
done
for c in 'gh issue view 1 --json title' 'gh pr view 1 > /tmp/pr.txt' 'git -C .worktrees/1-x rebase origin/main' \
  'git -C .worktrees/1-x log -1 > /tmp/log.txt' 'git -C .worktrees/1-x fetch origin main' \
  'rex split -s s --split=right -- bash -c "cd .worktrees/1-x && claude"' 'scripts/lane start 1 x' \
  "printf x > ~/.claude/projects/p/memory/trap_x.md" "cat > $mem/trap_y.md <<'EOF'${nl}rule${nl}EOF" \
  'ls src 2>/dev/null' 'grep -rn foo src > /tmp/hits.txt' 'echo hi > docs/agents/x.md' 'npm run lint 2>&1 | tail -5' \
  'echo x >&2' 'echo x 2>&1 >/dev/null' 'git commit -m "mv src > x"'; do
  runh "$foreman" "$main" "$(bj "$c")"; allow "AC2 foreman Bash allow: $c"
done

# AC3: missing jq, missing or failing lib, or no repo: the foreman gate denies and says why
nojq="$tmpd/nojq"; mkdir -p "$nojq"
for b in git cat dirname basename wc awk sed tr readlink head; do ln -s "$(command -v "$b")" "$nojq/$b"; done
J="$(obj file_path "$main/scripts/a.sh")"; OUT="$(cd "$main" && PATH="$nojq" "$BASH" "$foreman" <<<"$J" 2>&1)"; RC=$?
closed "AC3 foreman no jq" "jq"
cp_gate() { rm -rf "$tmpd/g"; mkdir -p "$tmpd/g/lib"; cp "$foreman" "$uitaste" "$tmpd/g/"; }
cp_gate
run "$tmpd/g/foreman-no-code-gate.sh" "$main" "$(obj file_path "$main/scripts/a.sh")"; closed "AC3 foreman lib missing" "tool-paths"
printf 'return 1\n' >"$tmpd/g/lib/tool-paths.sh"
run "$tmpd/g/foreman-no-code-gate.sh" "$main" "$(obj file_path "$main/scripts/a.sh")"; closed "AC3 foreman lib fails" "FOREMAN GATE"
printf 'tool_paths_gate() { false; }\n' >"$tmpd/g/lib/tool-paths.sh"
run "$tmpd/g/foreman-no-code-gate.sh" "$main" "$(obj file_path "$main/scripts/a.sh")"; closed "AC3 foreman lib function fails" "FOREMAN GATE"
run "$foreman" "$tmpd/norepo" "$(obj file_path "$tmpd/norepo/a.md")"; closed "AC3 foreman outside a repo" "git repository"
settings="$repo/.claude/settings.json"
hook_cmd() { jq -r --arg h "$1" '[.hooks.PreToolUse[] | .hooks[] | select(.command | contains($h)) | .command][0] // empty' "$settings"; }
OUT="$(cd "$tmpd/norepo" && bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$(obj file_path a.md)" 2>&1)"; RC=$?
closed "AC3 settings foreman hook outside a repo" "FOREMAN GATE"

# AC4: empty file_path or unrecognised path key: resolve the real path or deny
run "$foreman" "$main" '{"tool_name":"Write","tool_input":{"file_path":""}}'; deny "AC4 foreman empty file_path"
run "$foreman" "$main" '{"tool_name":"Write","tool_input":{"file_path":"","path":"src/a.ts"}}'; deny_reason "AC4 foreman empty file_path falls to path" "$FD"
run "$foreman" "$main" '{"tool_name":"Write","tool_input":{"file_path":"","path":"scripts/a.sh"}}'; allow "AC4 foreman empty file_path falls to allowed path"
run "$foreman" "$main" '{"tool_name":"Edit","tool_input":{"target":"src/a.ts"}}'; deny "AC4 foreman unknown path key"
run "$foreman" "$main" "$(tj NotebookEdit notebook_path src/n.ipynb)"; deny_reason "AC4 foreman notebook_path read" "$FD"

# AC5: hooks, settings, symlinks into src/, relative paths resolved against the real cwd, src/x.md
for p in .claude/hooks/foreman-no-code-gate.sh .claude/hooks/new.sh .claude/settings.json .claude/settings.local.json \
  src/x.md docs/agents/link.ts scripts/srclink/new.ts scripts/dangling.ts .worktrees/1-x/src/a.ts; do
  run "$foreman" "$main" "$(obj file_path "$main/$p")"; deny "AC5 foreman deny $p"
done
run "$foreman" "$main/src" "$(obj file_path scripts/x.sh)"; deny "AC5 foreman relative to cwd src/"
run "$foreman" "$main/src" "$(obj file_path README.md)"; deny "AC5 foreman relative md in src/"
run "$foreman" "$main" "$(jq -nc --arg c "$main/src" '{tool_name:"Write",cwd:$c,tool_input:{file_path:"scripts/x.sh"}}')"; deny "AC5 foreman relative to input cwd"
run "$foreman" "$main/docs" "$(obj file_path ../src/x.ts)"; deny "AC5 foreman ../ relative"
for p in README.md .claude/agents/x.md docs/agents/x.md .worktrees/1-x/.review-results/r.md; do
  run "$foreman" "$main" "$(obj file_path "$main/$p")"; allow "AC5 foreman still allowed $p"
done
runh "$foreman" "$main" "$(obj file_path "$mem/trap_x.md")"; allow "AC5 foreman memory file"
runh "$foreman" "$main" "$(obj file_path "$mem/MEMORY.md")"; allow "AC5 foreman memory index"
for p in "$tmpd/x.md" "$home/.claude/projects/p/x.md" "$home/.claude/projects/p/q/memory/x.md" "$home/.claude/settings.json" \
  "$mem/../../../settings.json"; do
  runh "$foreman" "$main" "$(obj file_path "$p")"; deny "AC5 foreman outside repo $p"
done
OUT="$(cd "$lane" && printf '%s' "$(obj file_path "$main/src/a.ts")" | CLAUDE_PROJECT_DIR="$main" bash "$foreman" 2>&1)"; RC=$?
deny "AC5 foreman session cd'd into a worktree is still the foreman"

# AC6: ui-taste fails open with a visible warning; Write and Edit on lane-brief*.md are gated
rm -f "$sent"
J="$(obj file_path lane-brief.md)"; OUT="$(cd "$main" && PATH="$nojq" "$BASH" "$uitaste" <<<"$J" 2>&1)"; RC=$?
warned "AC6 ui no jq" "UI-TASTE GATE"
cp_gate
run "$tmpd/g/ui-taste-gate.sh" "$main" "$(obj file_path lane-brief.md)"; warned "AC6 ui lib missing" "UI-TASTE GATE"
OUT="$(cd "$tmpd/norepo" && bash -c "$(hook_cmd ui-taste-gate.sh)" <<<"$(obj file_path lane-brief.md)" 2>&1)"; RC=$?
closed "AC6 settings ui hook outside a repo" "HOOK GUARD" # #137: the settings wrapper fails closed
run "$uitaste" "$main" "$(tj Edit file_path "$main/docs/lane-brief-1.md")"; deny_reason "AC6 ui Edit lane-brief" "$UD"
matcher_of() { jq -r --arg h "$1" '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains($h))) | .matcher][0] // ""' "$settings"; }
has_tools() { # name hook tools...
  local m n="$1" h="$2"; shift 2; m="|$(matcher_of "$h")|"
  for t in "$@"; do [[ "$m" == *"|$t|"* ]] || { bad "$n: matcher '$m' lacks $t"; return; }; done; ok
}
has_tools "AC6 ui matcher" ui-taste-gate.sh Write Edit MultiEdit
has_tools "AC1/AC2 foreman matcher" foreman-no-code-gate.sh Write Edit MultiEdit NotebookEdit Bash

# AC7: a lane session is never blocked, even with jq missing
run "$foreman" "$lane" "$(bj 'echo x > src/a.ts')"; allow "AC7 lane Bash write"
run "$foreman" "$lane" "$(tj NotebookEdit notebook_path src/n.ipynb)"; allow "AC7 lane NotebookEdit"
run "$foreman" "$lane" "$(obj file_path .claude/hooks/x.sh)"; allow "AC7 lane hooks edit"
J="$(obj file_path src/a.ts)"; OUT="$(cd "$lane" && PATH="$nojq" "$BASH" "$foreman" <<<"$J" 2>&1)"; RC=$?
allow "AC7 lane no jq"

if [[ -f "$repo/.github/workflows/ci.yml" ]]; then  # CI wiring is a consumer concern; the template repo has no CI
# AC8: this script runs in CI
if [[ "$(jq -r '.scripts["test:hooks"] // ""' "$repo/package.json")" == *tool-paths-gates.test.sh* ]]; then ok; else bad "AC8 npm run test:hooks runs this script"; fi
if grep -q 'npm run test:hooks' "$repo/.github/workflows/ci.yml"; then ok; else bad "AC8 ci.yml runs npm run test:hooks"; fi
fi

# --- #1091 review round ---
# a long Bash command must finish well inside the 10 s hook timeout (timeout = allow)
body="$(yes 'moves logic from scripts to docs, see the issue for the full context ok' | head -n 800 | tr '\n' ' ')"
fast "AC3 foreman 57 KB Bash command" 8000 "$foreman" "$(bj "gh pr create --body \"$body\"; echo x > src/a.ts")"
deny_reason "AC3 foreman 57 KB Bash command still checked" "FOREMAN GATE"
J="$(jq -nc --arg c "gh pr create --body \"$body$body\"" '{tool_name:"Bash",tool_input:{command:$c}}')"
run "$foreman" "$main" "$J"; deny_reason "AC3 foreman Bash command over 64 KB" "too large"
for spec in '> a ' 'rm a b '; do # worst cases under the cap: many redirects, many operands
  J="$(jq -nc --arg c "$(yes "$spec" | head -n 15000 | tr -d '\n' | head -c 65000)" '{tool_name:"Bash",tool_input:{command:$c}}')"
  fast "AC3 foreman 64 KB of '$spec'" 8000 "$foreman" "$J" # finishes (allow or deny) before the hook timeout
done
# APFS is case-insensitive: .claude/HOOKS is .claude/hooks (on Linux it is a different directory)
if [[ -e "$main/.GIT" ]]; then
  for p in .claude/HOOKS/a.sh .claude/Settings.json; do
    run "$foreman" "$main" "$(obj file_path "$main/$p")"; deny "AC5 foreman case-folded $p"
    run "$foreman" "$main" "$(bj "echo x > $p")"; deny "AC2 foreman Bash case-folded $p"
  done
fi
upper_main="$(printf '%s' "$main" | tr '[:lower:]' '[:upper:]')"
if [[ -d "$upper_main" ]]; then # only on a case-insensitive filesystem
  run "$foreman" "$main" "$(bj "echo x > $upper_main/src/a.ts")"; deny "AC2 foreman Bash case-folded absolute repo path"
fi
# more common write patterns
for c in 'cd - ; echo x > src/a.ts' 'cd nosuchdir; echo x > src/a.ts' 'echo x >| src/a.ts' '(cd src && echo x > a.ts)' \
  'pushd src && echo x > a.ts' 'patch -p1 < /tmp/fix.diff'; do
  run "$foreman" "$main" "$(bj "$c")"; deny "AC2 foreman Bash deny: $c"
done
# no false denies on quoted text, heredoc bodies and read-only git apply
for c in "gh issue comment 1 --body 'Next step -> src/a.ts'" 'gh pr create --body "moves logic from scripts > src; rm src/x"' \
  "cat > $mem/trap_z.md <<'EOF'${nl}sed -i '' s/x/y/ src/a.ts${nl}cp .env.local .worktrees/9-x/${nl}EOF" \
  "cat > $mem/trap_w.md <<-EOF${nl}${tab}echo x > src/a.ts${nl}${tab}EOF${nl}ls" 'git apply --check /tmp/x.diff' \
  'git checkout -b x' 'find docs -name "*.md"' "gh pr view 1 --json body -q .body | grep -c '>'"; do
  runh "$foreman" "$main" "$(bj "$c")"; allow "AC2 foreman Bash allow: $c"
done
# re-review: quote or heredoc state must never hide later commands
for c in "# don't forget${nl}echo hi > src/a.ts" "echo hi # it's${nl}cp x src/a.ts" "# don't${nl}echo > src/a.ts${nl}# it's" \
  "echo \$'a\\'b'; cp x src/a.ts" "cat <<END-NOTE${nl}body${nl}END-NOTE${nl}cp x src/a.ts" \
  "echo \$(( mask << shift ))${nl}cp x src/a.ts" \
  "git commit -m \"\$(cat <<'EOF'${nl}fix 12\" screens${nl}EOF${nl})\" && sed -i s/a/b/ src/a.ts" \
  "cd $tmpd/nonexist; echo x > src/a.ts"; do
  run "$foreman" "$main" "$(bj "$c")"; deny "AC2 foreman Bash deny (re-review): $c"
done
# shellcheck disable=SC2016 # literal $HOME: the gate must expand it itself
for c in "cd ~/.claude/projects/p/memory && cat > trap_y.md <<'EOF'${nl}x${nl}EOF" \
  'cd "$HOME/.claude/projects/p/memory" && echo x >> MEMORY.md' "mkdir -p $tmpd/scr && cd $tmpd/scr && echo hi > notes.txt" \
  "cat > $mem/t.md <<'EOF'${nl}it's \"x > src/a.ts${nl}EOF" "git commit -m \"\$(cat <<'EOF'${nl}don't panic${nl}EOF${nl})\"" \
  "cd - ; cd $main && echo hi > docs/agents/x.md"; do
  runh "$foreman" "$main" "$(bj "$c")"; allow "AC2 foreman Bash allow (re-review): $c"
done
# --- foreman review round (PR #1099) ---
# timeout fail-open: long paths and cd chains deny fast; an internal deadline denies on expiry
for len in 16384 61440; do
  J="$(jq -nc --arg c "rm $(yes a/ | head -n $((len / 2)) | tr -d '\n') src/a.ts" '{tool_name:"Bash",tool_input:{command:$c}}')"
  fast "AC3 foreman rm with a ${len}-char path" 8000 "$foreman" "$J"; deny_reason "AC3 foreman rm with a ${len}-char path" "FOREMAN GATE"
done
J="$(jq -nc --arg c "$(yes 'cd a;' | head -n 600 | tr -d '\n') echo x > src/a.ts" '{tool_name:"Bash",tool_input:{command:$c}}')"
fast "AC3 foreman 600 cd commands" 8000 "$foreman" "$J"; deny_reason "AC3 foreman 600 cd commands" "FOREMAN GATE"
run "$foreman" "$main" "$(obj file_path "$main/docs/agents/$(aa 1100).md")"; deny_reason "AC3 foreman Write path over 1024" "FOREMAN GATE"
OUT="$(cd "$main" && FOREMAN_GATE_DEADLINE_S=0 bash "$foreman" <<<"$(bj 'echo hi > docs/agents/x.md')" 2>&1)"; RC=$?
deny_reason "AC3 foreman internal deadline denies on expiry" "took too long"
OUT="$(cd "$main" && FOREMAN_GATE_DEADLINE_S=99 bash "$foreman" <<<"$(bj 'echo hi > docs/agents/x.md')" 2>&1)"; RC=$?
allow "AC3 foreman deadline override cannot exceed 5 s (still allows normal work)"
if grep -q 'FOREMAN_GATE_DEADLINE_S:-5}' "$foreman" && grep -q 'deadline -le 5' "$foreman"; then ok; else bad "AC3 deadline is capped at 5 s"; fi
# false denies the foreman hits in normal work
mkdir -p "$main/.next" "$main/node_modules" "$main/.git"; touch "$main/.env.local" "$main/.git/index.lock"
for c in 'rm -rf .next' 'rm -rf node_modules && npm ci' 'rm .git/index.lock' 'rm -f .git/index.lock' 'echo X=1 > .env.local' \
  'mkdir -p .worktrees/1-x/.review-results' 'cp src/a.ts /tmp/x' 'rsync -a src/ /tmp/bk/' 'git -C .worktrees/1-x restore .' \
  'git -C .worktrees/1-x checkout -- src/a.ts' 'git restore --staged src/a.ts' 'ls /tmp/*.log | xargs rm' 'xargs rm -f < /tmp/list' \
  "git commit -m \"\$(cat <<'EOF'${nl}Fix the \"thing${nl}make output -> src/a.ts${nl}EOF${nl})\"" \
  "perl -MList::Util=sum -e 'print 1' src/a.ts"; do
  runh "$foreman" "$main" "$(bj "$c")"; allow "AC2 foreman Bash allow (foreman round): $c"
done
# cheap bypasses
for c in '\rm src/a.ts' 'sudo -n rm src/a.ts' 'sudo -u root rm src/a.ts' 'env -i rm src/a.ts' 'nice rm src/a.ts' \
  'nice -n 5 rm src/a.ts' 'timeout 5 rm src/a.ts' 'time -p rm src/a.ts' "rm \\${nl}src/a.ts" "echo x > \\${nl}src/a.ts" \
  'echo x > ~/.claude/settings.json' 'cp /tmp/s ~/.claude/settings.local.json' 'mv src/a.ts /tmp/a.ts' 'cp /tmp/x src/new.ts'; do
  runh "$foreman" "$main" "$(bj "$c")"; deny "AC2 foreman Bash deny (foreman round): $c"
done
if [[ -f "$repo/.github/workflows/ci.yml" ]]; then  # CI wiring is a consumer concern; the template repo has no CI
# the shell linter covers the hook scripts in CI (lint:hooks, next to lint:shell)
lint="$(jq -r '.scripts["lint:hooks"] // ""' "$repo/package.json")"
for s in .claude/hooks/foreman-no-code-gate.sh .claude/hooks/ui-taste-gate.sh .claude/hooks/lib/tool-paths.sh; do
  if [[ "$lint" == *"$s"* ]]; then ok; else bad "lint:hooks covers $s"; fi
done
if grep -q 'npm run lint:hooks' "$repo/.github/workflows/ci.yml"; then ok; else bad "ci.yml runs npm run lint:hooks"; fi
fi
# nocasematch only on a case-insensitive filesystem
if grep -q '/.GIT" ]] && nocase=1' "$foreman" && ! grep -q '^ *shopt -s nocasematch' "$foreman"; then ok; else bad "nocasematch limited to case-insensitive filesystems"; fi
# --- foreman round 2 ---
# one slow string step can't be interrupted by the deadline: long words deny up front
x6k="$(aa 6000)"
for c in "\"$(aa 5000)\"" "\"$(aa 8000)\"" "\"$x6k\"; echo hi > src/a.ts" "cd \"$x6k\"; echo hi > src/a.ts" \
  "git -C \"$x6k\" apply /tmp/p" "$(aa 65000)"; do
  J="$(jq -nc --arg c "$c" '{tool_name:"Bash",tool_input:{command:$c}}')"
  fast "AC3 foreman long word (${#c} chars)" 8000 "$foreman" "$J"; deny_reason "AC3 foreman long word (${#c} chars)" "over 1024"
done
# the settings wrapper finds the repo through CLAUDE_PROJECT_DIR when the cwd is outside any repo
cp -R "$repo/.claude/hooks/." "$main/.claude/hooks/"
J="$(obj file_path "$main/docs/agents/x.md")"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main" bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$J" 2>&1)"; RC=$?
allow "AC3 settings foreman hook from a non-repo cwd uses CLAUDE_PROJECT_DIR"
J="$(obj file_path "$main/src/a.ts")"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main" bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$J" 2>&1)"; RC=$?
deny "AC3 settings foreman hook from a non-repo cwd still denies product code"
J="$(obj file_path "lane-brief.md")"; rm -f "$sent"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main" bash -c "$(hook_cmd ui-taste-gate.sh)" <<<"$J" 2>&1)"; RC=$?
deny_reason "AC6 settings ui hook from a non-repo cwd uses CLAUDE_PROJECT_DIR" "$UD"
# CLAUDE_PROJECT_DIR may point at a subdirectory of the repo: the wrapper resolves the root from it
J="$(obj file_path "$main/docs/agents/x.md")"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main/src" bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$J" 2>&1)"; RC=$?
allow "AC3 settings foreman hook with CLAUDE_PROJECT_DIR in a subdirectory"
J="$(obj file_path "$main/src/a.ts")"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main/src" bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$J" 2>&1)"; RC=$?
deny "AC3 settings foreman hook with CLAUDE_PROJECT_DIR in a subdirectory still denies src"
J="$(obj file_path "lane-brief.md")"; rm -f "$sent"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$main/src" bash -c "$(hook_cmd ui-taste-gate.sh)" <<<"$J" 2>&1)"; RC=$?
deny_reason "AC6 settings ui hook with CLAUDE_PROJECT_DIR in a subdirectory" "$UD"
J="$(obj file_path "$main/docs/agents/x.md")"
OUT="$(cd "$tmpd/norepo" && CLAUDE_PROJECT_DIR="$tmpd/norepo" bash -c "$(hook_cmd foreman-no-code-gate.sh)" <<<"$J" 2>&1)"; RC=$?
closed "AC3 settings foreman hook with CLAUDE_PROJECT_DIR outside any repo fails closed" "FOREMAN GATE"
# wrapper option values and builtin
for c in 'timeout -s KILL 5 rm src/a.ts' 'timeout -k 5 5 rm src/a.ts' 'builtin command rm src/a.ts' 'env -u FOO rm src/a.ts' \
  'ionice -c 3 rm src/a.ts'; do
  run "$foreman" "$main" "$(bj "$c")"; deny "AC2 foreman Bash deny (round 2): $c"
done
# case-sensitive option matching (nocasematch only for paths)
for c in 'perl -I src/lib x.pl' 'perl -Isrc/lib -e 1' 'perl -Iinclude -e 1' 'git -C .worktrees/1-x -c a=b apply /tmp/p.diff'; do
  run "$foreman" "$main" "$(bj "$c")"; allow "AC2 foreman Bash allow (round 2): $c"
done
# a heredoc ends at its delimiter: later commands are checked again
run "$foreman" "$main" "$(bj "cat > /tmp/x <<'EOF'${nl}hi${nl}EOF${nl}echo x > src/a.ts")"; deny "AC2 foreman Bash write after heredoc"

echo "passed=$pass failed=$fail"
[[ $fail -eq 0 ]]
