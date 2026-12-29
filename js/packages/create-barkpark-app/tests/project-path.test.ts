// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execa } from 'execa'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'

const cli = fileURLToPath(new URL('../dist/index.js', import.meta.url))
const flags = ['--skip-install', '--skip-git', '--template', 'website-starter']

describe('create-barkpark-app [directory]', () => {
  let cwd: string

  beforeEach(async () => {
    cwd = await mkdtemp(join(tmpdir(), 'cba-path-'))
  })

  afterEach(async () => {
    await rm(cwd, { recursive: true, force: true })
  })

  it.each([
    { args: ['--yes', '--template='] },
    { args: ['-t', ''] },
  ])('rejects an empty template before creating a directory with $args', async ({ args }) => {
    const result = await execa('node', [cli, 'my-site', '--skip-install', '--skip-git', ...args], {
      cwd,
      reject: false,
      timeout: 10_000,
    })

    expect(result.exitCode).toBe(1)
    expect(result.stderr).toContain('Unknown template "". Available: website-starter, blog-starter')
    expect(await readdir(cwd)).toEqual([])
  }, 60_000)

  it('--yes creates the nested directory and uses only its last part as the name', async () => {
    const result = await execa('node', [cli, 'apps/my-site/', '--yes', ...flags], { cwd })

    expect(await readdir(cwd)).toEqual(['apps'])
    const manifest = await readFile(join(cwd, 'apps', 'my-site', 'package.json'), 'utf8')
    expect(JSON.parse(manifest)).toMatchObject({ name: 'my-site' })
    const output = result.stdout.replace(/\x1b\[[0-9;]*m/g, '')
    expect(output).toMatch(/cd '?apps[/\\]my-site'?/)
  }, 60_000)

  it('prints a relative cd path for a parent starting with a dash', async () => {
    const result = await execa('node', [cli, './-apps/my-site', '--yes', ...flags], { cwd })

    expect(await readdir(join(cwd, '-apps', 'my-site'))).toContain('package.json')
    const output = result.stdout.replace(/\x1b\[[0-9;]*m/g, '')
    expect(output).toMatch(/^  cd '?\.\/-apps[/\\]my-site'?$/m)
  }, 60_000)

  it('keeps the space in the directory but gives the package a valid name', async () => {
    await execa('node', [cli, 'apps/ _site', ...flags], { cwd })

    const manifest = await readFile(join(cwd, 'apps', ' _site', 'package.json'), 'utf8')
    expect(JSON.parse(manifest)).toMatchObject({ name: 'site' })
    const config = await readFile(join(cwd, 'apps', ' _site', 'barkpark.config.ts'), 'utf8')
    expect(config).toContain("name: '_site'")
  }, 60_000)

  it('checks the requested absolute directory even without --yes', async () => {
    const target = join(cwd, 'apps', 'my-site')
    await mkdir(target, { recursive: true })
    await writeFile(join(target, 'notes.txt'), 'existing file')

    const result = await execa('node', [cli, target, ...flags], { cwd, reject: false })

    expect(result.exitCode).toBe(1)
    expect(result.stderr).toContain(target)
    expect(result.stderr).toContain('is not empty')
    expect(await readdir(cwd)).toEqual(['apps'])
    expect(await readdir(target)).toEqual(['notes.txt'])
  }, 60_000)
})
