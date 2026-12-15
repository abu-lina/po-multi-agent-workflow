#!/usr/bin/env bash
# Tests for .claude/hooks/ui-taste-gate.sh
# Red/green: pipe JSON into the hook, check deny vs allow output.
set -euo pipefail

HOOK=".claude/hooks/ui-taste-gate.sh"
REPO_NAME="$(basename "$(git rev-parse --show-toplevel)")"
SENTINEL="$(git rev-parse --absolute-git-dir)/ui-taste-invoked"

pass=0
fail_count=0

ok()    { echo "  PASS: $1"; (( pass++ )) || true; }
flunk() { echo "  FAIL: $1"; (( fail_count++ )) || true; }

# Cleanup before tests
rm -f "$SENTINEL"

echo "--- ui-taste-gate tests ---"
OLD_SENTINEL="/tmp/.${REPO_NAME}-ui-taste-invoked"

# 1. Without sentinel: lane-brief*.md must be denied
out=$(printf '{"tool_input":{"file_path":"lane-brief-foo.md"}}' | bash "$HOOK" 2>&1)
if printf '%s' "$out" | grep -q '"deny"'; then
  ok "without sentinel: lane-brief*.md is denied"
else
  flunk "without sentinel: expected deny, got: $out"
fi

# 2. With sentinel: same filename must be allowed (hook exits 0, no deny in output)
touch "$SENTINEL"
out=$(printf '{"tool_input":{"file_path":"lane-brief-foo.md"}}' | bash "$HOOK" 2>&1)
if printf '%s' "$out" | grep -q '"deny"'; then
  flunk "with sentinel: expected allow but got deny: $out"
else
  ok "with sentinel: lane-brief*.md is allowed"
fi
rm -f "$SENTINEL"

# 3. Non-matching filename: always allowed even without sentinel
out=$(printf '{"tool_input":{"file_path":"README.md"}}' | bash "$HOOK" 2>&1)
if printf '%s' "$out" | grep -q '"deny"'; then
  flunk "non-matching file: should always allow, got deny: $out"
else
  ok "non-matching file: always allowed"
fi

# 4. Nested path with matching basename: must deny without sentinel
out=$(printf '{"tool_input":{"file_path":"docs/lane-brief-26.md"}}' | bash "$HOOK" 2>&1)
if printf '%s' "$out" | grep -q '"deny"'; then
  ok "nested path with matching basename: denied without sentinel"
else
  flunk "nested path: expected deny for docs/lane-brief-26.md, got: $out"
fi

# 5. Old /tmp sentinel no longer satisfies the gate
touch "$OLD_SENTINEL"
out=$(printf '{"tool_input":{"file_path":"lane-brief-26.md"}}' | bash "$HOOK" 2>&1)
rm -f "$OLD_SENTINEL"
if printf '%s' "$out" | grep -q '"deny"'; then ok "old /tmp sentinel is ignored"; else flunk "old /tmp sentinel allowed: $out"; fi

# 6. Sentinel older than 8 hours is ignored
touch -t 200001010000 "$SENTINEL"
out=$(printf '{"tool_input":{"file_path":"lane-brief-26.md"}}' | bash "$HOOK" 2>&1)
rm -f "$SENTINEL"
if printf '%s' "$out" | grep -q '"deny"'; then ok "stale sentinel is ignored"; else flunk "stale sentinel allowed: $out"; fi

# 7. Deny message names the .git path
out=$(printf '{"tool_input":{"file_path":"lane-brief-26.md"}}' | bash "$HOOK" 2>&1)
if printf '%s' "$out" | grep -q "touch .*/ui-taste-invoked" && ! printf '%s' "$out" | grep -q "/tmp/"; then ok "deny hint names the .git path"; else flunk "deny hint wrong: $out"; fi

echo ""
echo "Results: $pass passed, $fail_count failed"
[[ "$fail_count" -eq 0 ]]
