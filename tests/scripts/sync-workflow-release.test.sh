#!/usr/bin/env bash
# Tests for #105: versioned workflow sync against a local fixture template (no network).
# Run directly: bash tests/scripts/sync-workflow-release.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { "$@" >/dev/null 2>&1 && echo 1 || echo 0; }

work="$(mktemp -d "${TMPDIR:-/tmp}/sync-release-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Keep the real claude CLI out of the run; the plugin check only warns.
mkdir -p "$work/bin"
printf '#!/bin/sh\nexit 0\n' > "$work/bin/claude"; chmod +x "$work/bin/claude"
export PATH="$work/bin:$PATH"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

sync_files() { sed -n '/^SYNC_FILES=(/,/^)/p' "$ROOT/scripts/sync-workflow.sh" | grep '^  ' | sed 's/^  //'; }

# Fixture template: every synced and init-only file from this checkout, tagged v1.0.0, then v1.1.0.
tpl="$work/template"
mkdir -p "$tpl"
git -C "$tpl" init -q -b main
for f in $(sync_files) docs/agents/review.md docs/agents/setup-decisions.md AGENTS.md scripts/verify templates/sync-workflow.yml; do
  [[ -f "$ROOT/$f" ]] || continue
  mkdir -p "$tpl/$(dirname "$f")"; cp "$ROOT/$f" "$tpl/$f"
done
git -C "$tpl" add -A && git -C "$tpl" commit -qm v1.0.0 && git -C "$tpl" tag v1.0.0
echo "# v1.1.0 change" >> "$tpl/docs/agents/lane.md"
echo "# v1.1.0 change" >> "$tpl/reference/operate.md"
git -C "$tpl" commit -qam v1.1.0 && git -C "$tpl" tag v1.1.0
echo "# main-only change" >> "$tpl/docs/agents/lane.md"
git -C "$tpl" commit -qam "main only"
# Pre-releases and stray tags are not releases, even though they sort higher.
git -C "$tpl" tag v9.0.0-rc1 && git -C "$tpl" tag zzz-stray
export WORKFLOW_TEMPLATE_URL="file://$tpl"

# Fresh consumer: a git repo with only the sync script and its hook, committed.
new_consumer() {
  local c="$work/$1"
  mkdir -p "$c/scripts" "$c/.claude/hooks"
  git -C "$c" init -q -b main
  cp "$ROOT/scripts/sync-workflow.sh" "$c/scripts/"
  cp "$ROOT/.claude/hooks/sync-workflow-on-start.sh" "$c/.claude/hooks/"
  echo "local" > "$c/reference-local.txt"
  git -C "$c" add -A && git -C "$c" commit -qm init
  echo "$c"
}
run_sync() { (cd "$1" && shift && bash scripts/sync-workflow.sh "$@" 2>&1); }
run_hook() { (cd "$1" && bash .claude/hooks/sync-workflow-on-start.sh 2>&1); }
commit_all() { git -C "$1" add -A && git -C "$1" commit -qm sync >/dev/null; }
vtag() { local t _; read -r t _ < "$1/.workflow-version" 2>/dev/null; echo "$t"; }
# A clone of the fixture template (tags included) for cases that add or move tags.
fork_template() { git clone -q "$tpl" "$work/$1" && git -C "$work/$1" tag -l | grep -q . && echo "$work/$1"; }
changes() { git -C "$1" status --porcelain; }

# --- AC1: latest release tag, not main; .workflow-version; --ref overrides ---
c="$(new_consumer ac1)"
out="$(run_sync "$c")"
check "AC1 sync uses the latest release tag and writes .workflow-version" \
  "$([[ "$(vtag "$c")" == "v1.1.0" ]] && echo 1 || echo 0)"
check "AC1 synced files come from the tag, not main" \
  "$(grep -q 'v1.1.0 change' "$c/docs/agents/lane.md" 2>/dev/null && ! grep -q 'main-only' "$c/docs/agents/lane.md" && echo 1 || echo 0)"
c="$(new_consumer ac1-ref)"
run_sync "$c" --ref v1.0.0 >/dev/null
check "AC1 --ref <tag> overrides the latest tag" \
  "$([[ "$(vtag "$c")" == "v1.0.0" ]] && ! grep -q 'v1.1.0 change' "$c/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"
run_sync "$c" --ref main >/dev/null
check "AC1 --ref main syncs the template's main" \
  "$([[ "$(vtag "$c")" == "main" ]] && grep -q 'main-only' "$c/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"

# --- AC2: already at the latest tag ---
c="$(new_consumer ac2)"
run_sync "$c" >/dev/null; commit_all "$c"
out="$(run_sync "$c")"
check "AC2 prints 'up to date v1.1.0' when already at the latest tag" "$(grep -qx 'up to date v1.1.0' <<<"$out" && echo 1 || echo 0)"
check "AC2 changes no file when already at the latest tag" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"

# --- AC3: .workflow-ignore skips a synced file ---
c="$(new_consumer ac3)"
mkdir -p "$c/reference"; echo "mine" > "$c/reference/operate.md"
printf '# local edits\nreference/operate.md\n' > "$c/.workflow-ignore"
commit_all "$c"
out="$(run_sync "$c")"
check "AC3 prints 'skipping reference/operate.md (.workflow-ignore)'" \
  "$(grep -qF 'skipping reference/operate.md (.workflow-ignore)' <<<"$out" && echo 1 || echo 0)"
check "AC3 ignored file is not changed" "$([[ "$(cat "$c/reference/operate.md")" == "mine" ]] && echo 1 || echo 0)"
check "AC3 other files still sync" "$(grep -q 'v1.1.0 change' "$c/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"

# --- AC4: .workflow-ignore outside SYNC_FILES or with .. is refused ---
for bad in "AGENTS.md" "docs/agents/../../etc/passwd" ".github/workflows/ci.yml"; do
  c="$(new_consumer "ac4-$RANDOM")"
  printf '%s\n' "$bad" > "$c/.workflow-ignore"; commit_all "$c"
  out="$(run_sync "$c")"; rc=$?
  check "AC4 refuses .workflow-ignore entry '$bad' with an error" "$([[ $rc -ne 0 ]] && grep -qi 'workflow-ignore' <<<"$out" && echo 1 || echo 0)"
  check "AC4 changes nothing for '$bad'" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"
done

# --- AC5: --init installs the weekly workflow if missing; normal sync never touches .github/workflows ---
c="$(new_consumer ac5)"
run_sync "$c" >/dev/null
check "AC5 a normal sync never writes .github/workflows" "$([[ ! -e "$c/.github/workflows" ]] && echo 1 || echo 0)"
c="$(new_consumer ac5-init)"
out="$(run_sync "$c" --init)"
check "AC5 fresh --init prints no missing-file error for .workflow-version" "$(grep -q 'No such file' <<<"$out" && echo 0 || echo 1)"
check "AC5 --init copies templates/sync-workflow.yml to .github/workflows/sync-workflow.yml" \
  "$(yes_if cmp "$ROOT/templates/sync-workflow.yml" "$c/.github/workflows/sync-workflow.yml")"
echo "custom" > "$c/.github/workflows/sync-workflow.yml"; commit_all "$c"
run_sync "$c" --init --ref v1.0.0 >/dev/null
check "AC5 --init keeps an existing .github/workflows/sync-workflow.yml" \
  "$([[ "$(cat "$c/.github/workflows/sync-workflow.yml")" == "custom" ]] && echo 1 || echo 0)"
check "AC5 templates/sync-workflow.yml is not in SYNC_FILES" "$(sync_files | grep -q 'sync-workflow.yml' && echo 0 || echo 1)"

# --- AC6: weekly workflow shape (the GitHub run itself is not testable offline) ---
yml="$ROOT/templates/sync-workflow.yml"
check "AC6 workflow runs on cron and workflow_dispatch" "$(grep -q 'cron:' "$yml" 2>/dev/null && grep -q 'workflow_dispatch' "$yml" && echo 1 || echo 0)"
check "AC6 workflow declares contents: write and pull-requests: write" \
  "$(grep -qE '^\s+contents: write' "$yml" 2>/dev/null && grep -qE '^\s+pull-requests: write' "$yml" && echo 1 || echo 0)"
check "AC6 workflow uses no secret" "$(grep -q 'secrets\.' "$yml" 2>/dev/null && echo 0 || { [[ -f "$yml" ]] && echo 1 || echo 0; })"
check "AC6 workflow opens or updates one PR on chore/workflow-sync" \
  "$(grep -q 'chore/workflow-sync' "$yml" 2>/dev/null && grep -q 'sync workflow from template' "$yml" && grep -q 'gh pr edit' "$yml" && echo 1 || echo 0)"
check "AC6 workflow flags a .claude/settings.json change" "$(grep -q '\.claude/settings\.json' "$yml" 2>/dev/null && echo 1 || echo 0)"

# --- AC7: session-start hook only reports ---
c="$(new_consumer ac7)"
run_sync "$c" --ref v1.0.0 >/dev/null; commit_all "$c"
out="$(run_hook "$c")"
check "AC7 clean and behind: hook prints the behind line" \
  "$(grep -qxF 'workflow v1.0.0 is behind v1.1.0; merge the sync PR or run scripts/sync-workflow.sh' <<<"$out" && echo 1 || echo 0)"
check "AC7 clean and behind: hook changes no file" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"
run_sync "$c" >/dev/null; commit_all "$c"
out="$(run_hook "$c")"
check "AC7 clean and current: hook prints nothing" "$([[ -z "$out" ]] && echo 1 || echo 0)"
c2="$(new_consumer ac7-main)"; run_sync "$c2" --ref main >/dev/null; commit_all "$c2"
check "AC7 pinned to main: hook prints nothing" "$([[ -z "$(run_hook "$c2")" ]] && echo 1 || echo 0)"
git -C "$c" reset -q --hard HEAD~1   # back to v1.0.0
echo "edit" >> "$c/docs/agents/lane.md"
out="$(run_hook "$c")"
check "AC7 dirty (#119 AC2): hook prints exactly 'workflow v1.0.0 is behind v1.1.0; sync skipped: dirty checkout'" \
  "$([[ "$out" == "workflow v1.0.0 is behind v1.1.0; sync skipped: dirty checkout" ]] && echo 1 || echo 0)"
echo "not-a-synced-file" > "$c/.workflow-ignore"
check "#119 AC2 an invalid .workflow-ignore does not silence the behind line" \
  "$(grep -qF 'workflow v1.0.0 is behind v1.1.0' <<<"$(run_hook "$c")" && echo 1 || echo 0)"
rm "$c/.workflow-ignore"
check "AC7 dirty: hook changes no file" "$([[ "$(changes "$c")" == " M docs/agents/lane.md" ]] && echo 1 || echo 0)"

# --- AC8: docs/agents covers the release flow ---
doc="$(cat "$ROOT/docs/agents/sync.md" 2>/dev/null)"
for want in "gh release create" ".workflow-ignore" "Allow GitHub Actions to create and approve pull requests" "run no CI" ".github/workflows"; do
  check "AC8 docs/agents/sync.md mentions '$want'" "$(grep -qF "$want" <<<"$doc" && echo 1 || echo 0)"
done
check "AC8 docs/agents/sync.md is synced to consumers" "$(sync_files | grep -qx 'docs/agents/sync.md' && echo 1 || echo 0)"

# --- AC10: never go backward from an ahead consumer ---
c="$(new_consumer ac10)"
run_sync "$c" >/dev/null
echo "v2.0.0 0000000000000000000000000000000000000000" > "$c/.workflow-version"; commit_all "$c"
out="$(run_sync "$c")"; rc=$?
check "AC10 sync refuses to go backward from an ahead consumer" \
  "$([[ $rc -ne 0 ]] && grep -qF 'consumer v2.0.0 is ahead of v1.1.0; use --ref to downgrade' <<<"$out" && echo 1 || echo 0)"
check "AC10 ahead consumer: sync changes nothing" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"
out="$(run_hook "$c")"
check "AC10 hook says ahead, not behind" "$(grep -q 'ahead' <<<"$out" && ! grep -q 'behind' <<<"$out" && echo 1 || echo 0)"
run_sync "$c" --ref v1.0.0 >/dev/null
check "AC10 --ref downgrades an ahead consumer" "$([[ "$(vtag "$c")" == "v1.0.0" ]] && echo 1 || echo 0)"

# --- AC11: unreachable template, template without release tags ---
c="$(new_consumer ac11)"
for args in "" "--ref v1.0.0"; do
  # shellcheck disable=SC2086
  out="$(WORKFLOW_TEMPLATE_URL="file://$work/no-such-template" run_sync "$c" $args)"; rc=$?
  check "AC11 unreachable template ('$args'): git's error, our message, exit 1 not 128" \
    "$([[ $rc -eq 1 ]] && grep -q 'fatal:' <<<"$out" && grep -q 'cannot reach template' <<<"$out" && echo 1 || echo 0)"
done
check "AC11 unreachable template changes nothing" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"
notags="$(fork_template tpl-notags)"; git -C "$notags" tag -l | xargs git -C "$notags" tag -d >/dev/null
for args in "" "--init"; do
  # shellcheck disable=SC2086
  out="$(WORKFLOW_TEMPLATE_URL="file://$notags" run_sync "$c" $args)"; rc=$?
  check "AC11 no release tag ('$args'): plain message naming --ref main" \
    "$([[ $rc -ne 0 ]] && grep -q 'no release tag' <<<"$out" && grep -qF -- '--ref main' <<<"$out" && echo 1 || echo 0)"
done
check "AC11 no release tag changes nothing" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"

# --- AC12: symlinks in the template are refused ---
sl="$(fork_template tpl-symlink)"
rm "$sl/reference/polish.md"; ln -s /etc/hosts "$sl/reference/polish.md"
git -C "$sl" add -A && git -C "$sl" commit -qm symlink && git -C "$sl" tag v1.2.0
c="$(new_consumer ac12)"
out="$(WORKFLOW_TEMPLATE_URL="file://$sl" run_sync "$c")"; rc=$?
check "AC12 symlinked file: sync refuses and reports the path" \
  "$([[ $rc -ne 0 ]] && grep -q 'symlink' <<<"$out" && grep -qF 'reference/polish.md' <<<"$out" && echo 1 || echo 0)"
check "AC12 symlinked file: nothing changed" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"
sd="$(fork_template tpl-symlink-dir)"
git -C "$sd" mv .claude/hooks/lib real-lib && ln -s ../../real-lib "$sd/.claude/hooks/lib"
git -C "$sd" add -A && git -C "$sd" commit -qm "symlink dir" && git -C "$sd" tag v1.2.0
out="$(WORKFLOW_TEMPLATE_URL="file://$sd" run_sync "$c")"; rc=$?
check "AC12 file under a symlinked dir: sync refuses and reports the path" \
  "$([[ $rc -ne 0 ]] && grep -q 'symlink' <<<"$out" && grep -qF '.claude/hooks/lib' <<<"$out" && echo 1 || echo 0)"
check "AC12 symlinked dir: nothing changed" "$([[ -z "$(changes "$c")" ]] && echo 1 || echo 0)"

# --- AC13: strict tag chooser, tag + commit SHA recorded, moved tag reported ---
odd="$(fork_template tpl-odd)"
git -C "$odd" commit -q --allow-empty -m v1.9.0 && git -C "$odd" tag v1.9.0
echo "# v1.10.0 change" >> "$odd/docs/agents/lane.md"
git -C "$odd" commit -qam v1.10.0 && git -C "$odd" tag -a v1.10.0 -m v1.10.0
git -C "$odd" commit -q --allow-empty -m odd
git -C "$odd" tag z/refs/tags/v9.9.9 && git -C "$odd" tag v9.9.9x && git -C "$odd" tag release/v8.0.0
c="$(new_consumer ac13)"
WORKFLOW_TEMPLATE_URL="file://$odd" run_sync "$c" >/dev/null
check "AC13 tag chooser ignores odd tag names and picks the highest vX.Y.Z (v1.10.0)" "$([[ "$(vtag "$c")" == "v1.10.0" ]] && echo 1 || echo 0)"
check "AC13 .workflow-version records the tag and its commit SHA" \
  "$([[ "$(cat "$c/.workflow-version")" == "v1.10.0 $(git -C "$odd" rev-parse 'v1.10.0^{commit}')" ]] && echo 1 || echo 0)"
commit_all "$c"
out="$(WORKFLOW_TEMPLATE_URL="file://$odd" run_sync "$c")"
check "AC13 annotated tag at the recorded commit is up to date" "$(grep -qx 'up to date v1.10.0' <<<"$out" && echo 1 || echo 0)"
out="$(WORKFLOW_TEMPLATE_URL="file://$odd" run_hook "$c")"
check "AC13 hook ignores odd tag names" "$([[ -z "$out" ]] && echo 1 || echo 0)"
echo "# moved" >> "$odd/reference/operate.md"
git -C "$odd" commit -qam moved && git -C "$odd" tag -f -a v1.10.0 -m moved >/dev/null
out="$(WORKFLOW_TEMPLATE_URL="file://$odd" run_sync "$c")"
check "AC13 sync reports a moved tag and resyncs" \
  "$(grep -q 'v1.10.0 moved' <<<"$out" && grep -q '# moved' "$c/reference/operate.md" && echo 1 || echo 0)"
check "AC13 moved tag: .workflow-version has the new SHA" \
  "$([[ "$(cat "$c/.workflow-version")" == "v1.10.0 $(git -C "$odd" rev-parse 'v1.10.0^{commit}')" ]] && echo 1 || echo 0)"

# --- AC14: weekly workflow checkout and push ---
check "AC14 workflow checks out the default branch" "$(grep -qF 'ref: ${{ github.event.repository.default_branch' "$yml" && echo 1 || echo 0)"
check "AC14 workflow pushes with --force-with-lease, never plain --force" \
  "$(grep -q 'git push --force-with-lease' "$yml" && ! grep -qE -- '--force( |$)' "$yml" && echo 1 || echo 0)"
check "AC14 actions/checkout is pinned to a commit SHA" "$(grep -qE 'uses: actions/checkout@[0-9a-f]{40}( |$)' "$yml" && echo 1 || echo 0)"

# --- AC15: hook bounds ls-remote; dirty line only when behind ---
mkdir -p "$work/tbin"
printf '#!/bin/sh\necho "$*" > "%s/timeout.args"\nshift\nexec "$@"\n' "$work" > "$work/tbin/timeout"; chmod +x "$work/tbin/timeout"
c="$(new_consumer ac15)"; run_sync "$c" >/dev/null; commit_all "$c"
(cd "$c" && PATH="$work/tbin:$PATH" bash .claude/hooks/sync-workflow-on-start.sh >/dev/null 2>&1)
check "AC15 hook runs ls-remote under 'timeout 5' when timeout exists" "$(grep -q '^5 git .*ls-remote' "$work/timeout.args" 2>/dev/null && echo 1 || echo 0)"
echo "edit" >> "$c/docs/agents/lane.md"
check "AC15 dirty but current: hook prints nothing" "$([[ -z "$(run_hook "$c")" ]] && echo 1 || echo 0)"

# --- AC16: docs ---
for want in "no CI checks" "required status check" "first release tag"; do
  check "AC16 docs/agents/sync.md mentions '$want'" "$(grep -qF "$want" <<<"$doc" && echo 1 || echo 0)"
done

# --- Self-overwrite guard: sync replaces its own script with different content and still finishes ---
so="$(fork_template tpl-selfwrite)"
{ for _ in $(seq 400); do echo 'echo CORRUPTED; exit 3'; done; cat "$ROOT/scripts/sync-workflow.sh"; } > "$so/scripts/sync-workflow.sh"
git -C "$so" commit -qam selfwrite && git -C "$so" tag v1.2.0
c="$(new_consumer selfwrite)"
out="$(WORKFLOW_TEMPLATE_URL="file://$so" run_sync "$c")"; rc=$?
check "sync that overwrites its own script with different content finishes cleanly" \
  "$([[ $rc -eq 0 ]] && grep -q '^Done\.' <<<"$out" && ! grep -q CORRUPTED <<<"$out" && cmp -s "$so/scripts/sync-workflow.sh" "$c/scripts/sync-workflow.sh" && echo 1 || echo 0)"

# --- #113 AC1: the rename-block hook settings.json registers is synced and executable ---
c="$(new_consumer i113-ac1)"
run_sync "$c" >/dev/null
check "#113 AC1 sync copies .claude/hooks/no-session-rename.sh and makes it executable" \
  "$([[ -x "$c/.claude/hooks/no-session-rename.sh" ]] && cmp -s "$ROOT/.claude/hooks/no-session-rename.sh" "$c/.claude/hooks/no-session-rename.sh" && echo 1 || echo 0)"

# --- #113 AC3: --worktree syncs a lane worktree; without it sync refuses and names the flag ---
c="$(new_consumer i113-ac3)"
wt="$c/.worktrees/1-lane"
git -C "$c" worktree add -q -b lane "$wt"
check "#113 AC3 fixture: lane worktree exists" "$([[ -f "$wt/.git" ]] && echo 1 || echo 0)"
out="$(run_sync "$wt")"; rc=$?
check "#113 AC3 without --worktree sync refuses in a worktree and names --worktree" \
  "$([[ $rc -ne 0 ]] && grep -qF 'run sync-workflow.sh from the main checkout, not a worktree' <<<"$out" && grep -qF -- '--worktree' <<<"$out" && echo 1 || echo 0)"
check "#113 AC3 without --worktree nothing changed" "$([[ -z "$(changes "$wt")" && ! -e "$wt/.workflow-version" ]] && echo 1 || echo 0)"
out="$(run_sync "$wt" --worktree)"; rc=$?
check "#113 AC3 --worktree syncs the worktree" \
  "$([[ $rc -eq 0 && "$(vtag "$wt")" == "v1.1.0" ]] && grep -q 'v1.1.0 change' "$wt/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"
check "#113 AC3 --worktree leaves the main checkout alone" "$([[ ! -e "$c/.workflow-version" ]] && echo 1 || echo 0)"
check "#113 AC3 the session-start hook never passes --worktree" \
  "$(grep -qF -- '--worktree' "$ROOT/.claude/hooks/sync-workflow-on-start.sh" && echo 0 || echo 1)"

# --- #113 AC4: docs explain updating an open sync PR branch from a lane ---
check "#113 AC4 docs/agents/sync.md explains updating a sync PR branch from a lane with a template clone at the tag" \
  "$(grep -qF 'git clone --depth 1 --branch' <<<"$doc" && grep -qF 'sync-workflow.sh --worktree' <<<"$doc" && grep -qF 'is older than the tag you want' <<<"$doc" && echo 1 || echo 0)"

# --- AC9: wired into scripts/verify ---
check "AC9 scripts/verify runs this test" "$(grep -qF 'tests/scripts/sync-workflow-release.test.sh' "$ROOT/scripts/verify" && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
