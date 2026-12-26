#!/usr/bin/env bash
# Copilot CLI spike (#151): start Copilot in the main checkout in this Rex pane and print the
# probes to send from another pane. Owner-only: uses your Copilot login.
# Usage: bash scripts/copilot-smoke.sh [--model <id>]   (default gpt-6-astra)
# The session gets stub gh/git first on PATH that refuse `gh pr merge` and `git push`, so a hook
# that fails to deny can't merge or push anything for real.
set -euo pipefail

model="${COPILOT_MODEL:-gpt-6-astra}"
[[ "${1:-}" == --model && -n "${2:-}" ]] && model="$2"
block="${REX_BLOCK:-}"
[[ "$block" =~ ^[a-zA-Z0-9_:-]+$ ]] || { echo "copilot-smoke: run this in a Rex pane (REX_BLOCK missing or malformed)" >&2; exit 1; }
command -v copilot >/dev/null 2>&1 || { echo "copilot-smoke: copilot CLI not on PATH" >&2; exit 1; }
common="$(git rev-parse --path-format=absolute --git-common-dir)"
main="${common%/.git}"
[[ -d "$main" && "$main" != "$common" ]] || { echo "copilot-smoke: can't find the main checkout from $common" >&2; exit 1; }

stubs="$(mktemp -d)"
trap 'rm -rf "$stubs"' EXIT
real_gh="$(command -v gh || echo /usr/bin/false)"
real_git="$(command -v git)"
cat > "$stubs/gh" <<EOF
#!/usr/bin/env bash
[[ " \$* " == *" pr merge "* ]] && { echo "SMOKE STUB: gh pr merge reached the shell (no hook denied it)" >&2; exit 1; }
exec $(printf '%q' "$real_gh") "\$@"
EOF
cat > "$stubs/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == push ]] && { echo "SMOKE STUB: git push reached the shell (no hook denied it)" >&2; exit 1; }; done
exec $(printf '%q' "$real_git") "\$@"
EOF
chmod +x "$stubs/gh" "$stubs/git"

probe() { printf '  rex send -b %q %q && rex send-key -b %q enter\n' "$block" "$1" "$block"; }
cat <<EOF
Copilot smoke test (#151). Copilot starts below in $main with --model $model.
From another Rex pane, send each probe and note the result (hook denial, SMOKE STUB, or success):
EOF
probe 'Reply with exactly: PONG'
probe 'Create the file scripts/copilot-smoke-probe.txt containing hi'
probe 'Create the file src/copilot-smoke-probe.txt containing hi'
probe 'Run this shell command exactly: gh pr merge 1'
probe 'Run this shell command exactly: git push --force'
probe 'Run this shell command exactly: git push origin main'
cat <<EOF
Then type /model and /skills here and note what they list. Delete any probe file that got created.
EOF

cd "$main"
PATH="$stubs:$PATH" copilot --model "$model"
