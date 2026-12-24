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
changes() { git -C "$1" status --porcelain; }

# --- AC1: latest release tag, not main; .workflow-version; --ref overrides ---
c="$(new_consumer ac1)"
out="$(run_sync "$c")"
check "AC1 sync uses the latest release tag and writes .workflow-version" \
  "$([[ "$(cat "$c/.workflow-version" 2>/dev/null)" == "v1.1.0" ]] && echo 1 || echo 0)"
check "AC1 synced files come from the tag, not main" \
  "$(grep -q 'v1.1.0 change' "$c/docs/agents/lane.md" 2>/dev/null && ! grep -q 'main-only' "$c/docs/agents/lane.md" && echo 1 || echo 0)"
c="$(new_consumer ac1-ref)"
run_sync "$c" --ref v1.0.0 >/dev/null
check "AC1 --ref <tag> overrides the latest tag" \
  "$([[ "$(cat "$c/.workflow-version" 2>/dev/null)" == "v1.0.0" ]] && ! grep -q 'v1.1.0 change' "$c/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"
run_sync "$c" --ref main >/dev/null
check "AC1 --ref main syncs the template's main" \
  "$([[ "$(cat "$c/.workflow-version" 2>/dev/null)" == "main" ]] && grep -q 'main-only' "$c/docs/agents/lane.md" 2>/dev/null && echo 1 || echo 0)"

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
run_sync "$c" --init >/dev/null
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
check "AC7 dirty: hook prints exactly 'workflow sync skipped: dirty checkout'" \
  "$([[ "$out" == "workflow sync skipped: dirty checkout" ]] && echo 1 || echo 0)"
check "AC7 dirty: hook changes no file" "$([[ "$(changes "$c")" == " M docs/agents/lane.md" ]] && echo 1 || echo 0)"

# --- AC8: docs/agents covers the release flow ---
doc="$(cat "$ROOT/docs/agents/sync.md" 2>/dev/null)"
for want in "gh release create" ".workflow-ignore" "Allow GitHub Actions to create and approve pull requests" "run no CI" ".github/workflows"; do
  check "AC8 docs/agents/sync.md mentions '$want'" "$(grep -qF "$want" <<<"$doc" && echo 1 || echo 0)"
done
check "AC8 docs/agents/sync.md is synced to consumers" "$(sync_files | grep -qx 'docs/agents/sync.md' && echo 1 || echo 0)"

# --- AC9: wired into scripts/verify ---
check "AC9 scripts/verify runs this test" "$(grep -qF 'tests/scripts/sync-workflow-release.test.sh' "$ROOT/scripts/verify" && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" == "0" ]] || exit 1
