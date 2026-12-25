// A new project's first `seed` must leave a site with content in it. The server
// refuses (428) to publish a stored draft nobody has reviewed; only a request of
// exactly create + publish of a NEW document goes straight through. This runs
// the seed of every generated starter against a small server with that rule.
import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import http from 'node:http'
import type { AddressInfo } from 'node:net'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { scaffold } from '../src/scaffold'
import { AVAILABLE_TEMPLATES, type TemplateName } from '../src/constants'

type Doc = Record<string, unknown>
const live = new Map<string, Doc>()
const drafts = new Map<string, Doc>()
let writes = 0
/** The server fails once this many writes have landed. */
let breakAfter = -1
/** Servers from before the review rule publish any stored draft at once. */
let reviews = true
/** Runs once, right before the next write: somebody else gets there first. */
let beforeWrite: ((key: string) => void) | undefined
const refused: number[] = []

const server = http.createServer((req, res) => {
  let raw = ''
  req.on('data', (c) => (raw += c))
  req.on('end', () => {
    const url = new URL(req.url ?? '/', 'http://x')
    const answer = (status: number, body: unknown) => {
      res.writeHead(status, { 'Content-Type': 'application/json' })
      res.end(JSON.stringify(body))
    }
    if (req.method === 'GET') {
      const key = url.pathname.split('/').slice(-2).join('/')
      const draft = url.searchParams.get('perspective') === 'drafts' ? drafts.get(key) : undefined
      const doc = draft ?? live.get(key)
      return doc ? answer(200, { result: doc }) : answer(404, { error: { code: 'not_found' } })
    }
    const { mutations } = JSON.parse(raw) as { mutations: Record<string, Doc>[] }
    const sent = mutations[0]!.create ?? mutations[0]!.createOrReplace
    beforeWrite?.(`${sent?._type}/${sent?._id}`)
    beforeWrite = undefined
    if (breakAfter === writes) return answer(503, { error: { code: 'storage_unavailable' } })
    const [first, second] = mutations
    const newPair =
      mutations.length === 2 &&
      Object.keys(first!).join() === 'create' &&
      Object.keys(second!).join() === 'publish' &&
      first!.create!._id === second!.publish!.id &&
      first!.create!._type === second!.publish!.type
    const nextLive = new Map(live)
    const nextDrafts = new Map(drafts)
    const refuse = (status: number) => {
      refused.push(status)
      answer(status, { error: { code: 'refused' } })
    }
    for (const m of mutations) {
      const created = m.create ?? m.createOrReplace
      if (created) {
        const key = `${created._type}/${created._id}`
        if (m.create && nextDrafts.has(key)) return refuse(409)
        nextDrafts.set(key, created)
      } else if (m.publish) {
        const key = `${m.publish.type}/${m.publish.id}`
        const doc = nextDrafts.get(key)
        if (!doc) return refuse(404)
        if (reviews && (!newPair || nextLive.has(key))) return refuse(428)
        nextLive.set(key, doc)
        nextDrafts.delete(key)
      }
    }
    live.clear()
    drafts.clear()
    nextLive.forEach((v, k) => live.set(k, v))
    nextDrafts.forEach((v, k) => drafts.set(k, v))
    writes += 1
    answer(200, { results: [] })
  })
})

let tmp: string
const dirs = new Map<TemplateName, string>()

beforeAll(async () => {
  await new Promise<void>((done) => server.listen(0, '127.0.0.1', done))
  vi.stubEnv('BARKPARK_API_URL', `http://127.0.0.1:${(server.address() as AddressInfo).port}`)
  tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'cba-seed-'))
  for (const template of AVAILABLE_TEMPLATES) {
    const targetDir = path.join(tmp, template)
    await scaffold({ template, targetDir, projectName: 'seed-fixture', pmCommand: 'pnpm' })
    dirs.set(template, targetDir)
  }
}, 60_000)

afterAll(async () => {
  vi.unstubAllEnvs()
  server.close()
  await fs.rm(tmp, { recursive: true, force: true })
})

/** Runs a generated app's seeds/seed.ts, as `pnpm seed` does, and returns its output. */
async function runSeed(template: TemplateName): Promise<{ out: string; failed: boolean }> {
  const lines: string[] = []
  const log = vi.spyOn(console, 'log').mockImplementation((l) => void lines.push(String(l)))
  const err = vi.spyOn(console, 'error').mockImplementation((l) => void lines.push(String(l)))
  const exit = vi.spyOn(process, 'exit').mockImplementation((() => undefined) as never)
  const before = process.exitCode
  process.exitCode = undefined
  try {
    vi.resetModules()
    await import(/* @vite-ignore */ pathToFileURL(path.join(dirs.get(template)!, 'seeds', 'seed.ts')).href)
    await vi.waitFor(() => {
      if (!exit.mock.calls.length && !lines.some((l) => l.startsWith('Seeded '))) throw new Error('still running')
    }, 10_000)
    return { out: lines.join('\n'), failed: exit.mock.calls.length > 0 || process.exitCode === 1 }
  } finally {
    process.exitCode = before
    log.mockRestore()
    err.mockRestore()
    exit.mockRestore()
  }
}

describe.each([
  ['website-starter', 8, 0, 'post/post-welcome'],
  ['blog-starter', 11, 1, 'post/post-welcome'],
] as const)('%s seed under publish review', (template, published, draftCount, one) => {
  it('publishes every sample, changes nothing the second time, and never touches your edits', async () => {
    live.clear()
    drafts.clear()
    writes = 0
    refused.length = 0

    const first = await runSeed(template)
    expect(first.failed, first.out).toBe(false)
    expect([live.size, drafts.size]).toEqual([published, draftCount])

    live.set(one, { title: 'My own words' })
    const written = writes
    const second = await runSeed(template)
    expect(second.failed, second.out).toBe(false)
    expect(writes).toBe(written)
    expect(live.get(one)).toEqual({ title: 'My own words' })

    // What the old seed left behind: saved, but never published.
    drafts.set(one, live.get(one)!)
    live.delete(one)
    const third = await runSeed(template)
    expect(third.failed).toBe(true)
    expect(third.out).toContain('/studio')
    expect(third.out).toContain('post post-welcome')
    expect(writes).toBe(written)
    expect(live.has(one)).toBe(false)
    expect(refused).toEqual([])
  })

  it('goes on where it stopped', async () => {
    live.clear()
    drafts.clear()
    writes = 0
    breakAfter = 4
    const broken = await runSeed(template)
    breakAfter = -1
    expect(broken.failed, broken.out).toBe(true)
    expect([live.size, drafts.size]).toEqual([4, 0])

    const resumed = await runSeed(template)
    expect(resumed.failed, resumed.out).toBe(false)
    expect([live.size, drafts.size]).toEqual([published, draftCount])
    expect(writes).toBe(published + draftCount)
  })

  it.each([
    ['that asks for a review', true],
    ['from before the review rule', false],
  ])('keeps what you wrote after it stopped halfway, on a server %s', async (_name, asks) => {
    live.clear()
    drafts.clear()
    writes = 0
    refused.length = 0
    reviews = asks
    try {
      breakAfter = 4
      expect((await runSeed(template)).failed).toBe(true)
      breakAfter = -1

      const [changed, reworked, unpublished] = [...live.keys()] as [string, string, string]
      // Changed and published, being changed right now, and taken off the site.
      live.set(changed, { title: 'My published words' })
      drafts.set(reworked, { title: 'My next version' })
      drafts.set(unpublished, { title: 'My hidden words' })
      live.delete(unpublished)
      // Written by you before the seed got that far.
      drafts.set(one, { title: 'My own welcome' })
      const theirs = {
        live: [changed, reworked].map((key) => [key, live.get(key)]),
        drafts: [reworked, unpublished, one].map((key) => [key, drafts.get(key)]),
      }

      for (let run = 0; run < 2; run += 1) {
        const again = await runSeed(template)
        expect(theirs.live.map(([key]) => [key, live.get(key as string)])).toEqual(theirs.live)
        expect(theirs.drafts.map(([key]) => [key, drafts.get(key as string)])).toEqual(theirs.drafts)
        expect([live.has(unpublished), live.has(one)]).toEqual([false, false])
        // Both hidden ones are named, and every other sample is in place.
        expect(again.failed).toBe(true)
        expect(again.out).toContain(unpublished.replace('/', ' '))
        expect(again.out).toContain(one.replace('/', ' '))
        expect([live.size, drafts.size]).toEqual([published - 2, draftCount + 3])
        expect(refused).toEqual([])
      }
    } finally {
      reviews = true
      breakAfter = -1
    }
  })

  it('stops when a document appears between the look and the write', async () => {
    for (const place of [drafts, live]) {
      live.clear()
      drafts.clear()
      writes = 0
      refused.length = 0
      let key = ''
      beforeWrite = (first) => {
        key = first
        place.set(key, { name: 'Somebody else' })
      }
      const run = await runSeed(template)
      expect(run.failed).toBe(true)
      expect(refused).toEqual([place === drafts ? 409 : 428])
      expect(place.get(key)).toEqual({ name: 'Somebody else' })
      expect(live.size + drafts.size).toBe(1)
    }
  })
})
