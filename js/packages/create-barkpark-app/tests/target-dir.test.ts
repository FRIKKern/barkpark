import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { promises as fs } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { AVAILABLE_TEMPLATES, SHARED_TEMPLATE_DIR } from '../src/constants'
import {
  ALLOWED_EXISTING_ENTRIES,
  ensureTargetEmpty,
  cleanupPartialScaffold,
} from '../src/target-dir'

/**
 * Proven against the real binary before this module existed: an EACCES on one
 * template file left 4 of 38 entries on disk, and the immediate retry died with
 * `Target directory "…" is not empty.` — one transient failure permanently
 * blocked the user. These tests pin the cleanup AND its two edges (a symlinked
 * target, a pre-existing empty dir), which a bare recursive rm gets wrong.
 */

let tmp: string

beforeEach(async () => {
  tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'cba-target-dir-'))
})

afterEach(async () => {
  await fs.rm(tmp, { recursive: true, force: true })
})

/** What scaffold() does before it throws: create the dir, write some files. */
async function writePartialScaffold(dir: string): Promise<void> {
  await fs.mkdir(path.join(dir, 'app'), { recursive: true })
  await fs.writeFile(path.join(dir, 'package.json'), '{}')
  await fs.writeFile(path.join(dir, 'app', 'page.tsx'), 'export default () => null')
}

describe('ensureTargetEmpty', () => {
  it('refuses a pre-existing non-empty directory and leaves its contents untouched', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(target)
    await fs.writeFile(path.join(target, 'PRECIOUS.txt'), 'user data')

    await expect(ensureTargetEmpty(target)).rejects.toThrow(
      `Target directory "${target}" is not empty.`,
    )
    expect(await fs.readFile(path.join(target, 'PRECIOUS.txt'), 'utf8')).toBe('user data')
  })

  it('rejects a target path that exists and is not a directory', async () => {
    const target = path.join(tmp, 'a-file')
    await fs.writeFile(target, 'not a dir')

    await expect(ensureTargetEmpty(target)).rejects.toThrow('exists and is not a directory')
  })

  it('reports createdByRun for an absent path and not for one the user made', async () => {
    const absent = path.join(tmp, 'absent')
    expect(await ensureTargetEmpty(absent)).toEqual({
      targetDir: absent,
      createdByRun: true,
      keep: [],
    })

    const preexisting = path.join(tmp, 'preexisting')
    await fs.mkdir(preexisting)
    expect(await ensureTargetEmpty(preexisting)).toEqual({
      targetDir: preexisting,
      createdByRun: false,
      keep: [],
    })
  })

  it('accepts a folder holding only allowed entries such as .git and records them', async () => {
    // `git init my-site && npx create-barkpark-app my-site`, plus Finder litter.
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(path.join(target, '.git'), { recursive: true })
    await fs.writeFile(path.join(target, '.DS_Store'), '')

    const state = await ensureTargetEmpty(target)
    expect(state.createdByRun).toBe(false)
    expect([...state.keep].sort()).toEqual(['.DS_Store', '.git'])
  })

  it('still refuses a folder with an allowed entry next to anything else', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(path.join(target, '.git'), { recursive: true })
    await fs.writeFile(path.join(target, 'index.html'), '<p>mine</p>')

    await expect(ensureTargetEmpty(target)).rejects.toThrow('is not empty.')
  })

  it('no template writes an allowed entry name at its top level, so the user copy is kept', async () => {
    // The choice for a kept LICENSE or .gitattributes: the user's copy wins.
    // scaffold() overwrites, so this holds only while no template ships one.
    const templatesDir = path.resolve(
      path.dirname(fileURLToPath(import.meta.url)),
      '..',
      'templates',
    )
    for (const name of [SHARED_TEMPLATE_DIR, ...AVAILABLE_TEMPLATES]) {
      const written = (await fs.readdir(path.join(templatesDir, name))).map((entry) =>
        entry === '_gitignore' ? '.gitignore' : entry.replace(/\.tmpl$/, ''),
      )
      expect(written.filter((entry) => ALLOWED_EXISTING_ENTRIES.includes(entry))).toEqual([])
    }
  })
})

describe('cleanupPartialScaffold', () => {
  it('clears a half-written scaffold so the retry guard passes again', async () => {
    const target = path.join(tmp, 'my-site')
    const state = await ensureTargetEmpty(target)
    await writePartialScaffold(target)

    // Without the cleanup this is exactly the shipped bug: the retry dies with
    // `Target directory "…" is not empty.`
    await expect(ensureTargetEmpty(target)).rejects.toThrow('is not empty.')

    await cleanupPartialScaffold(state)

    await expect(fs.stat(target)).rejects.toMatchObject({ code: 'ENOENT' })
    await expect(ensureTargetEmpty(target)).resolves.toEqual({
      targetDir: target,
      createdByRun: true,
      keep: [],
    })
  })

  it('keeps a symlinked target as a symlink and empties the real directory behind it', async () => {
    const real = path.join(tmp, 'real')
    const link = path.join(tmp, 'my-site')
    await fs.mkdir(real)
    await fs.symlink(real, link)

    const state = await ensureTargetEmpty(link)
    await writePartialScaffold(link)

    await cleanupPartialScaffold(state)

    expect((await fs.lstat(link)).isSymbolicLink()).toBe(true)
    expect(await fs.readdir(real)).toEqual([])
    await expect(ensureTargetEmpty(link)).resolves.toEqual({
      targetDir: link,
      createdByRun: false,
      keep: [],
    })
  })

  it('keeps a pre-existing empty directory the user created', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(target)

    const state = await ensureTargetEmpty(target)
    await writePartialScaffold(target)

    await cleanupPartialScaffold(state)

    expect((await fs.stat(target)).isDirectory()).toBe(true)
    expect(await fs.readdir(target)).toEqual([])
  })

  it('touches nothing when a symlink appeared where the guard saw an absent path', async () => {
    // The guard recorded createdByRun for an absent path; by cleanup time a
    // symlink stands there instead. This run only ever mkdirs, so that link —
    // and everything it points at — belongs to somebody else.
    const precious = path.join(tmp, 'precious')
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(precious)
    await fs.writeFile(path.join(precious, 'PRECIOUS.txt'), 'user data')

    const state = await ensureTargetEmpty(target)
    expect(state.createdByRun).toBe(true)
    await fs.symlink(precious, target)

    await cleanupPartialScaffold(state)

    expect((await fs.lstat(target)).isSymbolicLink()).toBe(true)
    expect(await fs.readFile(path.join(precious, 'PRECIOUS.txt'), 'utf8')).toBe('user data')
  })

  it('is a no-op when the scaffold threw before creating anything', async () => {
    const target = path.join(tmp, 'my-site')
    const state = await ensureTargetEmpty(target)

    await expect(cleanupPartialScaffold(state)).resolves.toBeUndefined()
    await expect(fs.stat(target)).rejects.toMatchObject({ code: 'ENOENT' })
  })

  it('leaves the user .git in place while removing what the failed scaffold wrote', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(path.join(target, '.git'), { recursive: true })
    await fs.writeFile(path.join(target, '.git', 'HEAD'), 'ref: refs/heads/main\n')
    await fs.writeFile(path.join(target, 'LICENSE'), 'MIT, mine')

    const state = await ensureTargetEmpty(target)
    await writePartialScaffold(target)

    await cleanupPartialScaffold(state)

    expect((await fs.readdir(target)).sort()).toEqual(['.git', 'LICENSE'])
    expect(await fs.readFile(path.join(target, '.git', 'HEAD'), 'utf8')).toBe(
      'ref: refs/heads/main\n',
    )
    expect(await fs.readFile(path.join(target, 'LICENSE'), 'utf8')).toBe('MIT, mine')
    await expect(ensureTargetEmpty(target)).resolves.toMatchObject({ createdByRun: false })
  })
})
