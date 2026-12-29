# Agent setup decisions

Context for future sessions. Written when the foreman + lanes workflow was adopted. Update this file when a decision changes; don't duplicate it elsewhere.

This file is **init-only**: `scripts/sync-workflow.sh` copies it at `--init` but never overwrites it. Edit it to record decisions specific to your project.

## Decisions

1. **Foreman + crew.** The foreman picks issues, proposes 2-3 lanes, waits for approval, reports status, triggers reviews and cleans up. It never writes code. Crew: 1 issue = 1 worktree = 1 agent = 1 PR. See `docs/agents/foreman.md`, `docs/agents/lane.md`.
2. **Parallelism from separate issues**, never from splitting one feature across agents. Parallel subagents exist for review only (security/authz, tests vs criteria, and project-specific roles from `docs/agents/review.md`). Findings are merged, deduplicated, ranked blocking / should-fix / nit.
3. **TDD per lane**: failing tests from acceptance criteria in a separate first commit, then implement, refactor, verify (all checks via `bash scripts/verify`).
4. **Issues**: labels `P0`-`P3`, `ready`, `area:*`, plus project-specific `type:*`. Only `ready` issues with acceptance criteria get a lane. Parallel lanes never share an `area:*`. Large issues are split into sub-issues first.
5. **Git rules**: work only inside your worktree; stage by explicit path; never commit `.env*`; push only your branch; never merge or push to `main`; only the foreman rebases a lane, when idle (decision 22). The owner merges, one PR at a time.
6. **Shared rules live in `AGENTS.md`** (most important first). Tool files only point to it.
7. **Prove one lane end to end** before running lanes in parallel.
8. **PR loop**: open a draft at first push with `Closes #N`, fix CI, answer reviews, stop after 3 failed fix attempts. See `docs/agents/pr-loop.md`.
9. **Foreman status** reads lane state from `.lane-signal` files and issue comments. The `Stop` hook writes `.lane-signal` automatically; the foreman polls it instead of a separate agent management service.
10. **Worktree per lane** in `.worktrees/<issue>-<slug>/`. `.env.lane` contains only `PORT` and `PLAYWRIGHT_BASE_URL`. `PORT=3000 + issue % 1000`. Tests and dev server run inside the worktree.
11. **Cleanup**: `lane done <issue>` after merge removes the worktree and checkout. GitHub auto-deletes merged branches. Worktrees whose checkout path disappeared are reported in status.
12. **Merge order**: branches must be up to date. *(Superseded 2026-12-23 by decision 22: the foreman rebases idle lanes.)*
13. **Resume** a lane from the main checkout (`lane <issue>` opens its existing Rex pane); never run `lane` inside `.worktrees/`.
14. **One learning file per issue.** Each lane adds `docs/ai/learnings/<issue>.md` in its PR and includes the one-sentence learning in the PR body and final issue comment. Per-issue files avoid merge conflicts when the foreman rebases a lane.
15. **Auto-dispatch is off.** The foreman proposes and the owner approves.
16. **Rex is the agent surface.** The foreman starts in the main repository pane; lanes start in a Rex pane opened inside the worktree. The default foreman is Claude Code on `claude-opus-5-5-high`; lanes default to Claude Code (Sonnet) or Copilot on Auto. Both accept a per-invocation model; Copilot also accepts a reasoning-effort value. *(Superseded 2026-12-21 by decision 20: lanes are Claude Code only.)*
17. **Permissions are scoped where possible.** Copilot lanes auto-approve only the required write, run, git, and selected GitHub issue/PR tools, with explicit denies for merge, rebase, and PR merge. Never use `--allow-all-paths`, `--allow-all`, or `--yolo`. *(Superseded 2026-12-21 by decision 21: Copilot lanes no longer exist.)*
18. **Folder trust is never changed automatically** for a new worktree.
19. **Lane environment files stay minimal.** `.env.lane` contains only `PORT` and `PLAYWRIGHT_BASE_URL`; lane creation does not copy `.env.local` or other secrets. A lane created its own placeholder and passed CI without owner credentials — that's the target.
20. **2026-12-21: Copilot is an advisor, not a lane agent** (uflow #1215). A Copilot session worked on two issues outside the workflow: unlabelled comments, empty worktrees, no pane, no signal. Now `scripts/advisor start <issue> <job>` is the one way to run Copilot: foreman only, after an explicit PO yes, one at a time, scratch folder outside the repo, one labelled comment on the issue. Lanes refuse `copilot` and `opencode`. The handoff comes from the pane wrapper, not from the Stop hook, so lane signals are unchanged. See `docs/agents/advisor.md`.
21. **2026-12-22: the advisor is headless and driven by the foreman** (uflow #1222). No pane: `scripts/advisor start` runs `copilot -p`, `ask` resumes the same session, `finish` posts. The PO talks only to the foreman. `copilot login` into an isolated home does not save a token, so the PAT (Copilot Requests only) lives in the macOS login keychain and goes to Copilot per run through the environment (`scripts/advisor token`). `web_fetch` allows all URLs by PO decision. See `docs/agents/advisor.md`.
21. **2026-12-21: the advisor gets no git, no gh and no credentials** (uflow #1215 review). Copilot matches command stems only, so allowed `git grep`, `git diff` and `gh issue comment` accepted flags that ran commands, wrote files and leaked `.env*`. The advisor reads a repo snapshot and an issue file the script prepares, runs under `env -i` with `HOME` and a fresh `COPILOT_HOME` inside the scratch folder and a `--available-tools` allowlist (view, rg, glob, web_fetch, create, apply_patch; no shell), and the script checks the final text for secrets, fences the note in a code block and posts it. Still never use a blanket-permission flag.
22. **2026-12-23: one sync rule, the foreman rebases idle lanes** (#93). The docs contradicted each other on who may rebase and who merges. PO decision: only the foreman rebases a lane onto `origin/main`, only while the lane is idle, and pushes with `--force-with-lease`. On conflict the foreman aborts and briefs the lane. The owner merges, one PR at a time. Lane limit is 5 (`LANE_MAX`).
23. **2026-12-26: a Copilot foreman, Copilot still not a lane** (#152, #155). This narrows decisions 20-21 for the Copilot foreman only. To run the workflow on Copilot credit, the PO may start the foreman as Copilot with `scripts/foreman start --agent copilot`. That session is the foreman, not an advisor, and follows `docs/agents/foreman.md` (Copilot foreman section). Lanes stay Claude Code, and the advisor rules (headless, no git, no gh, no credentials) still apply to every other Copilot session. Copilot permission rules match command stems only and Copilot ignores Claude's deny JSON, so the limits are hooks in `.github/hooks/copilot.json` that deny with exit 2. The foreman gates run there through `scripts/hooks/copilot-foreman-gates.sh`. Those hooks are speed bumps; the merge control is GitHub (bot token with the Write role, the `main` ruleset).
24. **2026-12-27: the foreman merges after the owner's checkpoint approval** (#139). This replaces "the owner merges" in decision 22. The owner's real check is the localhost checkpoint; after it they only pasted the commands they were given. Now their checkpoint "approved" also approves the merge: the Claude foreman runs `scripts/foreman merge`, which approves on GitHub as the owner, squash-merges with `--match-head-commit` and runs `scripts/lane done`; hard stops go back to the owner (foreman.md, Stage 6). `gh pr merge` left the `settings.json` deny list, which binds every role, for the role-aware hook `.claude/hooks/merge-role-gate.sh` (there, not `scripts/hooks/`, because Claude Code refuses agent writes to `.claude/hooks/`, so a lane can't edit its own copy to exit 0): a direct `gh pr merge` is denied to every role, and only the Claude foreman may run `scripts/foreman merge`. It shares one gh/git word scan with the Copilot guard (`.claude/hooks/lib/gh-git-scan.sh`). PO, 2026-12-29: no second ask unless a commit after the approval touches a protected path; `--po-ok` is an instruction the code can't enforce, written down as a known limit. The Copilot foreman's bot token can't merge, so there the owner merges with one click in GitHub. Releases still need the owner's yes. Dropped: opt-in auto-merge for low-risk PRs, and `--admin`.

## Project facts (fill in for your project)

<!-- Replace this section with your project's facts: -->
<!-- - Test runner and setup (e.g. Vitest, Jest, pytest) -->
<!-- - CI pipeline file(s) and required checks -->
<!-- - Package manager and any install quirks -->
<!-- - Database setup needed for tests (none / local / remote) -->
<!-- - Ports: how the dev server and Playwright resolve PORT -->
<!-- - Excluded paths from lint/tsc/docker -->

## GitHub settings (owner maintains)

<!-- Replace this section with your project's GitHub settings: -->
<!-- - Branch protection ruleset: required checks, up-to-date policy -->
<!-- - Merge method (squash / merge / rebase) -->
<!-- - Automatically delete head branches: on/off -->
<!-- - Merge queue: enabled or not -->
