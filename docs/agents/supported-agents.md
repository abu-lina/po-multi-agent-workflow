# Supported agents

Lane agents are Claude Code only. A lane is a Claude Code session in a `.worktrees/<issue>-<slug>/` checkout, following `docs/agents/lane.md`. `scripts/lane start <issue> <slug> copilot` (or `opencode`) refuses with "Lanes are Claude-only; use scripts/advisor for Copilot".

Copilot CLI is an advisor, not a lane agent. The foreman starts it for strategy, growth, research or a second opinion, after PO approval, with `scripts/advisor`. Rules, models and permissions: `docs/agents/advisor.md`.

Why: on 2026-12-21 a Copilot session worked on two issues outside the workflow and left no signal (`docs/agents/setup-decisions.md`, decision 20).
