// A starter page that narrows a type's documents in JS must read EVERY page of
// them first.
//
// `getDocs(type)` returns one page: the query route's default of 100 rows.
// The blog starter's tag and author pages filtered that page client-side
// (`allPosts.filter(p => p.tags?.some(...))`), so every match past the first
// 100 posts disappeared. Live, with 133 published posts all carrying one tag,
// /tags/<tag> listed 100. `getAllDocs` follows `hasMore` to the end.
//
// The rule pinned here: in either starter, a variable assigned from a
// one-page `getDocs(...)` is never `.filter(...)`ed.
import { afterAll, beforeAll, describe, it, expect, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { AVAILABLE_TEMPLATES, SHARED_TEMPLATE_DIR } from '../src/constants'
import { scaffold } from '../src/scaffold'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const TEMPLATES_DIR = path.resolve(HERE, '..', 'templates')

async function walk(dir: string): Promise<string[]> {
  let entries
  try {
    entries = await fs.readdir(dir, { withFileTypes: true })
  } catch {
    return []
  }
  const out: string[] = []
  for (const e of entries) {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) out.push(...(await walk(p)))
    else if (/\.tsx?$/.test(e.name)) out.push(p)
  }
  return out
}

describe('starter pages filter the whole type, not its first page', () => {
  for (const template of [...AVAILABLE_TEMPLATES, SHARED_TEMPLATE_DIR]) {
    it(`${template}: no .filter() over a one-page getDocs() result`, async () => {
      const offenders: string[] = []
      for (const file of await walk(path.join(TEMPLATES_DIR, template, 'app'))) {
        const src = await fs.readFile(file, 'utf8')
        for (const m of src.matchAll(/const\s+(\w+)\s*=\s*await\s+getDocs\s*</g)) {
          if (new RegExp(`\\b${m[1]}\\.filter\\(`).test(src)) {
            offenders.push(`${path.relative(TEMPLATES_DIR, file)}: ${m[1]} = getDocs(...) then ${m[1]}.filter(...)`)
          }
        }
      }
      expect(offenders).toEqual([])
    })
  }

  it('blog-starter tag and author pages read every post', async () => {
    for (const rel of ['app/tags/[slug]/page.tsx', 'app/authors/[id]/page.tsx']) {
      const src = await fs.readFile(path.join(TEMPLATES_DIR, 'blog-starter', rel), 'utf8')
      expect(src, rel).toMatch(/await getAllDocs<Post>\('post'(, POST_ORDER)?\)/)
    }
  })
})

// Run the scaffolded pages. Keep just the children of each JSX element.
vi.mock('server-only', () => ({}))
vi.mock('next/link', () => ({ default: 'a' }))
vi.mock('next/navigation', () => ({ notFound: vi.fn() }))
vi.mock('@barkpark/nextjs', () => ({}))
vi.mock('@barkpark/core', () => ({
  createClient: () => ({}),
  makeFilterExpression: (field: string, op: string, value: string) => ({ field, op, value }),
}))
vi.mock('@barkpark/nextjs/server', () => ({
  createBarkparkServer: () => ({ barkparkFetch: fetchPage }),
}))

type Query = { filters: unknown[]; limit: number; offset: number; order: string }
const posts = vi.fn<(query: Query) => unknown>()
function fetchPage({ type, query }: { type: string; query: Query }) {
  if (type === 'post') return { result: posts(query) }
  if (type === 'author') return { result: { _id: 'ada', name: 'Ada' } }
  return { result: { documents: [{ _id: 'oak', slug: 'tree', title: 'Oak' }] } }
}

describe('blog archive pages', () => {
  let dir: string
  beforeAll(async () => {
    vi.stubGlobal('React', {
      createElement: (_: unknown, props: unknown, ...children: unknown[]) => children,
    })
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'blog-archive-'))
    await scaffold({ template: 'blog-starter', targetDir: dir, projectName: 'garden', pmCommand: 'npm' })
  })

  afterAll(() => {
    vi.unstubAllGlobals()
  })

  async function read(route: string) {
    const page = await import(path.join(dir, 'app', route, 'page.tsx'))
    const rendered = await page.default({ params: Promise.resolve({ id: 'ada', slug: 'tree' }) })
    return rendered.flat(Infinity).join(' ')
  }

  it.each([
    ['authors/[id]', { field: '_references', op: 'eq', value: 'ada' }],
    ['tags/[slug]', { field: 'tags', op: 'has', value: 'oak' }],
  ] as const)('%s finds the only match at post 50,001 with one post query', async (route, filter) => {
    const last = { _id: 'last', title: 'Last post', author: { _ref: 'ada' }, tags: ['oak'] }
    const other = { _id: 'other', title: 'Other post', tags: ['ada'] }
    const all = [...Array<unknown>(49_999).fill({}), other, last]
    posts.mockReset().mockImplementation(({ filters, offset, limit }) => {
      const matches = filter.value === 'ada' ? [other, last] : [last]
      const hits = filters.length ? matches : all
      const documents = hits.slice(offset, offset + limit)
      return { documents, offset, hasMore: offset + documents.length < hits.length }
    })
    const text = await read(route)
    expect(text).toContain('Last post')
    expect(text).not.toContain('Other post')
    expect(posts).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({ filters: [filter] }))
  })

  it('keeps reading when the reference query itself exceeds the sitemap limit', async () => {
    posts.mockReset().mockImplementation(({ offset, limit }) => ({
      documents: offset < 50_000
        ? Array(limit).fill({ tags: ['ada'] })
        : [{ _id: 'last', title: 'Match beyond cap', author: 'ada' }],
      offset,
      hasMore: offset < 50_000,
    }))
    expect(await read('authors/[id]')).toContain('Match beyond cap')
  })

  it('follows short pages of references and keeps publication order', async () => {
    posts.mockReset().mockImplementation(({ offset }) => ({
      documents: [{ _id: String(offset), title: offset ? 'Older' : 'Newer', author: 'ada' }],
      offset,
      hasMore: offset === 0,
    }))
    expect(await read('authors/[id]')).toContain('Newer Older')
    expect(posts.mock.calls.map(([q]) => q.offset)).toEqual([0, 1])
    for (const [q] of posts.mock.calls) {
      expect(q.order).toMatch(/^publishedAt:desc,_createdAt:desc/)
    }
  })

  it.each([
    { documents: [], offset: 0, hasMore: true },
    { documents: [], offset: 0 },
    { documents: [], offset: 1, hasMore: false },
  ])('rejects an incomplete answer instead of reporting no posts (%j)', async (result) => {
    posts.mockReset().mockReturnValue(result)
    await expect(read('tags/[slug]')).rejects.toThrow(/incomplete/i)
  })

  it('still stops the sitemap at 50,000 posts', async () => {
    posts.mockReset().mockImplementation(({ limit, offset }) => ({
      documents: Array.from({ length: limit }, (_, i) => ({ slug: 'post-' + (offset + i) })),
      offset,
      hasMore: offset + limit < 50_001,
    }))
    const sitemap = await import(path.join(dir, 'app/sitemap.ts'))
    const entries: { url: string }[] = await sitemap.default()
    expect(entries.filter(({ url }) => url.includes('/posts/'))).toHaveLength(50_000)
    expect(posts).toHaveBeenCalledTimes(50)
  })
})
