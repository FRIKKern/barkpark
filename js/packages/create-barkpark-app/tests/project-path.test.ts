// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  realpath,
  rm,
  symlink,
  writeFile,
} from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { runInNewContext } from 'node:vm'
import { execa } from 'execa'
import ts from 'typescript'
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

  it('prints a cd command that reaches the project from a symlinked directory', async () => {
    // The shell remembers work/link, but the CLI sees data/current. `../site` differs between them.
    const root = await realpath(cwd)
    const link = join(root, 'work', 'link')
    const target = join(root, 'data', 'site')
    await mkdir(join(root, 'data', 'current'), { recursive: true })
    await mkdir(join(root, 'work', 'site'), { recursive: true })
    await symlink(join(root, 'data', 'current'), link)

    const result = await execa('node', [cli, target, '--yes', ...flags], { cwd: link })

    expect(await readdir(target)).toContain('package.json')
    const output = result.stdout.replace(/\x1b\[[0-9;]*m/g, '')
    const command = /^  (cd .+)$/m.exec(output)?.[1] ?? ''
    const shell = await execa(
      'bash',
      ['-c', 'cd "$1" && eval "$2" && pwd -P', 'bash', link, command],
      { cwd: root },
    )
    expect(shell.stdout).toBe(target)
  }, 60_000)

  it('keeps the space in the directory but gives the package a valid name', async () => {
    await execa('node', [cli, 'apps/ _site', ...flags], { cwd })

    const manifest = await readFile(join(cwd, 'apps', ' _site', 'package.json'), 'utf8')
    expect(JSON.parse(manifest)).toMatchObject({ name: 'site' })
    const config = await readFile(join(cwd, 'apps', ' _site', 'barkpark.config.ts'), 'utf8')
    expect(config).toContain("name: '_site'")
  }, 60_000)

  it.each([
    // The slash keeps the space in the directory. Trimming the title then leaves a final backslash.
    { arg: 'site\\ /', dir: 'site\\ ', title: 'site\\' },
    { arg: "it's", dir: "it's", title: "it's" },
    { arg: 'a\\b\nc\u2028d', dir: 'a\\b\nc\u2028d', title: 'a\\b\nc\u2028d' },
  ])('writes the title as a valid string in the config for $arg', async ({ arg, dir, title }) => {
    await execa('node', [cli, arg, '--yes', ...flags], { cwd })

    const config = await readFile(join(cwd, dir, 'barkpark.config.ts'), 'utf8')
    const { diagnostics = [] } = ts.transpileModule(config, { reportDiagnostics: true })
    expect(diagnostics.map((diagnostic) => diagnostic.messageText)).toEqual([])
    const literal = /^  name: (.+),$/m.exec(config)?.[1] ?? ''
    expect(literal).not.toBe('')
    expect(runInNewContext(literal)).toBe(title)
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
