#!/usr/bin/env bash
# Sync the PO multi-agent workflow from the template repo into this project.
#
# Usage:
#   bash scripts/sync-workflow.sh               # sync to the template's latest release tag
#   bash scripts/sync-workflow.sh --ref <tag>   # sync to a given tag, or --ref main
#   bash scripts/sync-workflow.sh --init        # first-time setup: also copy init-only files
#
# SYNCED files are overwritten on every run (process improvements propagate).
# The list is the SYNC_FILES array below; it is the only copy. The synced ref
# is recorded in .workflow-version.
#
# .workflow-ignore lists synced files this project keeps as its own, one path
# per line (# comments allowed). Every entry must be in SYNC_FILES.
#
# INIT-ONLY files are copied only on --init (never overwritten after that):
#   docs/agents/review.md
#   docs/agents/setup-decisions.md
#   AGENTS.md
#   scripts/verify
#   .github/workflows/sync-workflow.yml (from templates/sync-workflow.yml)
#
# After running --init, edit the init-only files to add project-specific content.
# WORKFLOW_TEMPLATE_URL overrides the template clone URL (tests use a local repo).

set -euo pipefail

# This file is in SYNC_FILES and overwrites itself mid-run; bash reads scripts
# incrementally, so parse the whole body (main) before running any of it.
main() {

TEMPLATE_REPO="abu-lina/po-multi-agent-workflow"
TEMPLATE_URL="${WORKFLOW_TEMPLATE_URL:-https://github.com/$TEMPLATE_REPO.git}"

SYNC_FILES=(
  docs/agents/lane.md
  docs/agents/foreman.md
  docs/agents/pr-loop.md
  docs/agents/triage.md
  docs/agents/diagnosing-bugs.md
  docs/agents/skills.md
  docs/agents/advisor.md
  docs/agents/supported-agents.md
  docs/agents/sync.md
  scripts/lane
  scripts/lane.sh
  scripts/review-bundle
  scripts/foreman-handover
  scripts/advisor
  .claude/settings.json
  .claude/hooks/fixed-proof-gate.sh
  .claude/hooks/post-write-check.sh
  .claude/hooks/on-stop-nudge.sh
  .claude/hooks/idea-detection-nudge.sh
  .claude/hooks/review-dispatch-nudge.sh
  .claude/hooks/sync-workflow-on-start.sh
  .claude/hooks/ui-taste-gate.sh
  .claude/hooks/strip-attribution.sh
  .claude/hooks/foreman-no-code-gate.sh
  .claude/hooks/foreman-no-read-src-gate.sh
  .claude/hooks/lib/tool-paths.sh
  scripts/hooks/tests/tool-paths-gates.test.sh
  scripts/hooks/lane-signal-notify.sh
  scripts/sync-workflow.sh
  reference/operate.md
  reference/polish.md
)

INIT_ONLY_FILES=(
  docs/agents/review.md
  docs/agents/setup-decisions.md
  AGENTS.md
  scripts/verify
)

INIT=0
REF=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --init) INIT=1 ;;
    --ref) [[ -n "${2:-}" ]] || { echo "--ref needs a tag or main" >&2; exit 1; }; REF="$2"; shift ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
  shift
done

root="$(git rev-parse --show-toplevel)" || { echo "not inside a git repo" >&2; exit 1; }
[[ "$root" == */.worktrees/* ]] && { echo "run sync-workflow.sh from the main checkout, not a worktree" >&2; exit 1; }

# Validate .workflow-ignore before touching anything.
IGNORED=()
if [[ -f "$root/.workflow-ignore" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"; line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" ]] && continue
    if [[ "$line" == *..* ]] || ! printf '%s\n' "${SYNC_FILES[@]}" | grep -qxF -- "$line"; then
      line="$(printf '%s' "$line" | tr -dc '[:print:]' | head -c 120)"
      echo "error: .workflow-ignore entry '$line' is not a synced file (must be in SYNC_FILES, no '..'); nothing changed" >&2
      exit 1
    fi
    IGNORED+=("$line")
  done < "$root/.workflow-ignore"
fi

if [[ -z "$REF" ]]; then
  # Releases are plain vX.Y.Z tags; pre-releases and other tags never count.
  REF="$(git ls-remote --tags --refs --sort=-v:refname "$TEMPLATE_URL" 2>/dev/null \
    | sed -n 's|.*refs/tags/\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$|\1|p' | head -n 1)"
  [[ -n "$REF" ]] || { echo "no release tag found in $TEMPLATE_URL; use --ref main" >&2; exit 1; }
fi
[[ "$REF" =~ ^[A-Za-z0-9._/-]{1,64}$ && "$REF" != -* ]] || { echo "invalid ref" >&2; exit 1; }

current="$(cat "$root/.workflow-version" 2>/dev/null || true)"
if [[ "$INIT" == 0 && "$REF" != main && "$REF" == "$current" ]]; then
  echo "up to date $REF"
  exit 0
fi

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/po-workflow-sync.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT

echo "Cloning template $REF from $TEMPLATE_URL..."
git clone --depth 1 --branch "$REF" "$TEMPLATE_URL" "$tmpdir/template" --quiet

copy_file() {
  local src="$tmpdir/template/$1" dst="$root/${2:-$1}"
  mkdir -p "$(dirname "$dst")"
  cp "$src" "$dst"
  # Preserve executable bit for scripts
  case "$1" in
    scripts/*|.claude/hooks/*) chmod +x "$dst" ;;
  esac
  echo "  updated $1"
}

# Check everything we'll copy before writing anything.
needed=("${SYNC_FILES[@]}")
[[ "$INIT" == 1 ]] && needed+=(templates/sync-workflow.yml)
for f in "${needed[@]}"; do
  [[ -f "$tmpdir/template/$f" ]] || { echo "template $REF is missing $f; nothing changed" >&2; exit 1; }
done

echo "Syncing workflow files..."
for f in "${SYNC_FILES[@]}"; do
  if [[ ${#IGNORED[@]} -gt 0 ]] && printf '%s\n' "${IGNORED[@]}" | grep -qxF -- "$f"; then
    echo "  skipping $f (.workflow-ignore)"
  else
    copy_file "$f"
  fi
done
echo "$REF" > "$root/.workflow-version"

if [[ "$INIT" == 1 ]]; then
  echo "Copying init-only files (first-time setup)..."
  for f in "${INIT_ONLY_FILES[@]}"; do
    if [[ -f "$root/$f" ]]; then
      echo "  skipping $f (already exists)"
    else
      copy_file "$f"
    fi
  done
  # Init-only: a normal sync never edits .github/workflows (GITHUB_TOKEN can't push those).
  if [[ -f "$root/.github/workflows/sync-workflow.yml" ]]; then
    echo "  skipping .github/workflows/sync-workflow.yml (already exists)"
  else
    copy_file templates/sync-workflow.yml .github/workflows/sync-workflow.yml
  fi
fi

# Check for the mattpocock-skills plugin
if ! claude --version >/dev/null 2>&1; then
  echo ""
  echo "WARNING: 'claude' CLI not found. Install Claude Code before using the workflow."
elif ! claude plugin list 2>/dev/null | grep -q mattpocock; then
  echo ""
  echo "WARNING: mattpocock-skills plugin not found."
  echo "  Install it with: claude plugin install mattpocock-skills"
  echo "  The /grill-with-docs and /code-review skills are required for lane step 6."
fi

echo ""
echo "Done. Run 'bash scripts/sync-workflow.sh --init' on first setup to also copy AGENTS.md,"
echo "scripts/verify, and the init-only docs. Edit those files for your project."

}

main "$@"; exit $?
