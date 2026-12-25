#!/usr/bin/env bash
# Tests for #119 (and #116): sync PR flags, one tag comparison, one PID-ownership check, YAML quotes.
# Run directly: bash tests/scripts/sync-polish.test.sh

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { if [[ "$2" == "1" ]]; then pass "$1"; else fail "$1"; fi; }
yes_if() { "$@" >/dev/null 2>&1 && echo 1 || echo 0; }

yml="$ROOT/templates/sync-workflow.yml"
hook="$ROOT/.claude/hooks/sync-workflow-on-start.sh"
sync="$ROOT/scripts/sync-workflow.sh"

# --- AC1: the sync PR body flags scripts and hooks next to settings.json ---
# Run the template's own body-building lines (from body= to "Changed files:") for a given file list.
flag_block="$(sed -n '/^ *body="Syncs/,/^ *body+="Changed files:"/p' "$yml")"
body_for() { bash -c 'tag=v9.9.9; files=("$@"); '"$flag_block"$'\nprintf "%s" "$body"' _ "$@"; }
for f in scripts/lane.sh .claude/hooks/no-session-rename.sh scripts/hooks/lane-signal-notify.sh; do
  check "AC1 sync PR body flags a changed $f" "$(yes_if grep -qi 'scripts or hooks changed' <<< "$(body_for docs/agents/lane.md "$f")")"
done
both="$(body_for .claude/settings.json scripts/lane.sh)"
check "AC1 sync PR body shows the scripts flag next to the settings.json flag" \
  "$(yes_if awk '/settings\.json` changed/{s=NR} /[Ss]cripts or hooks changed/{h=NR} END{exit !(s && h && h == s + 2)}' <<< "$both")"
check "AC1 sync PR body has no scripts flag when only docs change" \
  "$(grep -qi 'scripts or hooks changed' <<< "$(body_for docs/agents/lane.md reference/operate.md)" && echo 0 || echo 1)"

# --- AC3: one tag comparison, one PID-ownership check ---
check "AC3 the hook parses no tags itself (no ls-remote, no sort)" \
  "$(grep -vE '^\s*#' "$hook" | grep -qE 'ls-remote|sort ' && echo 0 || echo 1)"
check "AC3 the hook asks scripts/sync-workflow.sh --status" "$(yes_if grep -qE 'sync-workflow\.sh"? --status' "$hook")"
check "AC3 sync-workflow.sh compares versions in one place" \
  "$(yes_if [ "$(grep -vE '^\s*#' "$sync" | grep -c 'sort -t\.')" -eq 1 ])"
check "AC3 lane.sh resolves the owning PID in one function" \
  "$(yes_if [ "$(grep -c '_lane_orphan_group "\$1"' "$ROOT/scripts/lane.sh")" -eq 1 ])"

# --- AC4 (#116 AC1): single quotes in YAML scalars; comments and block scalars (run: |) are not YAML strings ---
dq="$(awk '
  ind >= 0 { match($0, /^ */); if ($0 ~ /^ *$/ || RLENGTH > ind) next; ind = -1 }
  /^ *#/ { next }
  /\|$/ { match($0, /^ */); ind = RLENGTH }
  /"/ { print NR": "$0 }
' ind=-1 "$yml")"
check "#116 AC1 every quoted YAML string uses single quotes${dq:+ (found: $dq)}" "$(yes_if [ -z "$dq" ])"
check "#116 AC1 the cron is '0 6 * * 1'" "$(yes_if grep -qF "cron: '0 6 * * 1'" "$yml")"

# --- AC4 (#116 AC2): still parses, cron value is unchanged ---
if command -v ruby >/dev/null 2>&1; then
  cron="$(ruby -ryaml -e 'd = YAML.load_file(ARGV[0]); puts (d["on"] || d[true])["schedule"][0]["cron"]' "$yml" 2>&1)"
elif python3 -c 'import yaml' >/dev/null 2>&1; then
  cron="$(python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); print(d.get("on", d.get(True))["schedule"][0]["cron"])' "$yml" 2>&1)"
else
  cron="skip"
fi
if [[ "$cron" == skip ]]; then
  echo "SKIP: #116 AC2 no YAML parser (ruby or python3 with PyYAML) installed"
else
  check "#116 AC2 template parses as YAML and the cron is '0 6 * * 1' (got: $cron)" "$(yes_if [ "$cron" == '0 6 * * 1' ])"
fi

echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
