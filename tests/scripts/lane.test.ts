import { spawnSync } from 'node:child_process'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { describe, expect, test } from 'vitest'

const __dirname = dirname(fileURLToPath(import.meta.url))
const LANE = resolve(__dirname, '../../scripts/lane')

function runLane(args: string[]) {
  const r = spawnSync('bash', [LANE, ...args], { encoding: 'utf8' })
  return { stderr: r.stderr?.trim() ?? '', stdout: r.stdout?.trim() ?? '', status: r.status ?? 1 }
}

const INVALID_AGENTS = ['gpt', 'gemini', 'bot', 'agent', 'COPILOT', 'DEVIN', 'CLAUDE']
const AGENT_ERROR = 'agent must be claude'
const CLAUDE_ONLY = 'Lanes are Claude-only; use scripts/advisor for Copilot'

describe('lane start: rejects invalid agent', () => {
  for (const bad of INVALID_AGENTS) {
    test(`agent "${bad}"`, () => {
      const { stderr, status } = runLane(['start', '123', 'my-slug', bad])
      expect(stderr).toBe(AGENT_ERROR)
      expect(status).toBe(1)
    })
  }
})

describe('lane start: refuses copilot and opencode', () => {
  for (const agent of ['copilot', 'opencode']) {
    test(`agent "${agent}"`, () => {
      const { stderr, status } = runLane(['start', '123', 'my-slug', agent])
      expect(stderr).toBe(CLAUDE_ONLY)
      expect(status).toBe(1)
    })
  }
})

describe('foreman: command is removed', () => {
  for (const agent of ['claude', 'copilot', 'devin', ...INVALID_AGENTS]) {
    test(`foreman ${agent} exits 2 (unknown command)`, () => {
      const { status } = runLane(['foreman', agent])
      expect(status).toBe(2)
    })
  }
})

// Worktree root is 2 dirs up from tests/scripts/; it lives inside .worktrees/ so the
// guard fires even when vitest is invoked from a different working directory.
const WORKTREE_DIR = resolve(__dirname, '../..')

test('lane done: errors when run from a worktree', () => {
  const r = spawnSync('bash', [LANE, 'done', '999'], { encoding: 'utf8', cwd: WORKTREE_DIR })
  expect(r.stderr?.trim()).toBe('run lane_done from the main checkout')
  expect(r.status).toBe(1)
})

test('lane start: errors when run from a worktree', () => {
  const r = spawnSync('bash', [LANE, 'start', '999', 'slug'], { encoding: 'utf8', cwd: WORKTREE_DIR })
  expect(r.stderr?.trim()).toBe('run lane from the main checkout, not a worktree')
  expect(r.status).toBe(1)
})

test('lane register: errors with no args', () => {
  const { stderr, status } = runLane(['register'])
  expect(stderr).toContain('usage: lane_register')
  expect(status).toBe(1)
})

test('lane register: errors with only issue arg', () => {
  const { stderr, status } = runLane(['register', '42'])
  expect(stderr).toContain('usage: lane_register')
  expect(status).toBe(1)
})

test('lane register: errors when run from a worktree', () => {
  const r = spawnSync('bash', [LANE, 'register', '999', 'blk123'], { encoding: 'utf8', cwd: WORKTREE_DIR })
  expect(r.stderr?.trim()).toBe('run lane register from the main checkout')
  expect(r.status).toBe(1)
})

test('lane register: appends LANE_BLOCK to .env.lane', () => {
  const { mkdirSync, writeFileSync, readFileSync, rmSync } = require('node:fs')
  const { join } = require('node:path')
  // Go up 4 levels: tests/scripts -> tests -> worktree -> .worktrees -> main checkout
  const mainRoot = resolve(__dirname, '../../../..')
  const fakeWorktree = join(mainRoot, '.worktrees', '9999-register-test')
  const envFile = join(fakeWorktree, '.env.lane')
  mkdirSync(fakeWorktree, { recursive: true })
  writeFileSync(envFile, 'PORT=3999\n')
  try {
    const r = spawnSync('bash', [LANE, 'register', '9999', 'block:abc-123'], {
      encoding: 'utf8',
      cwd: mainRoot,
    })
    expect(r.status).toBe(0)
    expect(readFileSync(envFile, 'utf8')).toContain('LANE_BLOCK=block:abc-123')
  } finally {
    rmSync(fakeWorktree, { recursive: true, force: true })
  }
})
