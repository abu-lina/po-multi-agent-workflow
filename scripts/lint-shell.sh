#!/usr/bin/env bash
# Shellcheck the scripts and hooks consumers sync, at info level, so they never break consumer lint (#110, #128).
# Called by scripts/verify. Skips with a note when shellcheck isn't installed.

set -euo pipefail

if ! command -v shellcheck > /dev/null; then
  echo "shellcheck not installed; skipping shell lint" >&2
  exit 0
fi
shellcheck -x -S info scripts/lane.sh scripts/lane scripts/sync-workflow.sh scripts/hooks/*.sh .claude/hooks/*.sh
