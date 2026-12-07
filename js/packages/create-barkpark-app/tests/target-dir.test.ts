import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { promises as fs } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { ensureTargetEmpty, cleanupPartialScaffold } from '../src/target-dir'
import { scaffold } from '../src/scaffold'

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

  it('accepts a folder holding only allowed entries such as .git and .DS_Store', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(path.join(target, '.git'), { recursive: true })
    await fs.writeFile(path.join(target, '.DS_Store'), '')

    const state = await ensureTargetEmpty(target)
    expect(state.createdByRun).toBe(false)
    expect([...state.keep].sort()).toEqual(['.DS_Store', '.git'])
  })

  it('still refuses when an allowed entry sits beside anything else', async () => {
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(path.join(target, '.git'), { recursive: true })
    await fs.writeFile(path.join(target, 'notes.txt'), 'user data')

    await expect(ensureTargetEmpty(target)).rejects.toThrow('is not empty.')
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

  it('leaves a pre-existing .git and LICENSE in place while removing written files', async () => {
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
})

describe('scaffold keep', () => {
  it("never writes over an entry the user already had: the user's copy wins", async () => {
    // tsconfig.json stands in for a kept entry a template also ships (no
    // starter ships LICENSE today), so the skip is exercised for real.
    const target = path.join(tmp, 'my-site')
    await fs.mkdir(target)
    await fs.writeFile(path.join(target, 'tsconfig.json'), 'MINE')

    const result = await scaffold({
      template: 'blog-starter',
      targetDir: target,
      projectName: 'keep-fixture',
      pmCommand: 'npm',
      keep: ['tsconfig.json'],
    })

    expect(await fs.readFile(path.join(target, 'tsconfig.json'), 'utf8')).toBe('MINE')
    expect(result.filesWritten).toBeGreaterThan(0)
    await expect(fs.stat(path.join(target, 'package.json'))).resolves.toBeTruthy()
  }, 30_000)
})
