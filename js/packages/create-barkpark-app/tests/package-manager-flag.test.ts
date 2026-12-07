// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// `npx create-barkpark-app` in a pnpm project installed with npm and printed npm
// next steps: the package manager was only sniffed from the user agent. The
// --use-npm/--use-pnpm/--use-yarn/--use-bun flags win over the sniff, and two of
// them at once are refused. Subprocess harness against dist/index.js, like
// hosted-demo-unavailable.
//
// MUTATION-VALIDITY: drop the override from detectPackageManager in src/pm.ts and
// the pnpm-under-npm cases go RED; drop the two-flag check in src/index.ts and the
// exit-1 case goes RED.

import { mkdtemp, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execa } from 'execa'
import { afterEach, describe, expect, it } from 'vitest'
import { detectPackageManager } from '../src/pm'

const pkgRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const cli = join(pkgRoot, 'dist', 'index.js')
const NPM_UA = 'npm/10.8.0 node/v22.0.0 darwin arm64 workspaces/false'

describe('detectPackageManager(override)', () => {
  const savedUa = process.env.npm_config_user_agent
  afterEach(() => {
    if (savedUa === undefined) delete process.env.npm_config_user_agent
    else process.env.npm_config_user_agent = savedUa
  })

  it('an explicit choice wins over the npm user agent', () => {
    process.env.npm_config_user_agent = NPM_UA
    expect(detectPackageManager('pnpm')).toEqual({
      name: 'pnpm',
      runCommand: 'pnpm',
      installCommand: 'pnpm install',
      execCommand: 'pnpm exec',
    })
    expect(detectPackageManager('bun').name).toBe('bun')
    expect(detectPackageManager().name).toBe('npm')
  })
})

describe('--use-<pm> flags (subprocess)', () => {
  let dir: string | undefined

  afterEach(async () => {
    if (dir) await rm(dir, { recursive: true, force: true })
    dir = undefined
  })

  it('--use-pnpm under an npm user agent prints pnpm next steps', async () => {
    dir = await mkdtemp(join(tmpdir(), 'cba-use-pnpm-'))
    const result = await execa(
      'node',
      [cli, 'my-app', '--use-pnpm', '-y', '--skip-install', '--skip-git'],
      { cwd: dir, reject: false, env: { npm_config_user_agent: NPM_UA, npm_execpath: '' } },
    )
    expect(result.exitCode).toBe(0)
    const out = result.stdout + result.stderr
    expect(out).toContain('pnpm install')
    expect(out).toContain('pnpm dev')
    // `pnpm install` contains `npm install`, so look for npm not preceded by p.
    expect(out).not.toMatch(/(?<!p)npm (install|run)\b/)
  }, 120_000)

  it('two --use flags exit 1 with one line and write nothing', async () => {
    dir = await mkdtemp(join(tmpdir(), 'cba-use-two-'))
    const result = await execa(
      'node',
      [cli, 'my-app', '--use-pnpm', '--use-yarn', '-y', '--skip-install', '--skip-git'],
      { cwd: dir, reject: false, env: { npm_config_user_agent: NPM_UA } },
    )
    expect(result.exitCode).toBe(1)
    expect(result.stderr).toContain('Pick one package manager, not --use-pnpm, --use-yarn.')
    await expect(stat(join(dir, 'my-app'))).rejects.toThrow()
  }, 60_000)
})
