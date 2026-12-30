import { readFileSync } from 'node:fs'
import { renderToStaticMarkup } from 'react-dom/server'
import * as jsx from 'react/jsx-runtime'
import ts from 'typescript'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { BarkparkNotFoundError, createClient } from '@barkpark/core'
import * as preload from '../src/preload'
import { createBarkparkServer } from '../src/server'

vi.mock('next/headers', () => ({ draftMode: async () => ({ isEnabled: false }) }))
beforeEach(() => {
  vi.stubGlobal('fetch', published)
})
afterEach(() => {
  vi.unstubAllGlobals()
})

const post = { _id: 'oak', slug: 'oak', title: 'Published oak', body: [] }
const props = { params: { slug: post.slug } }

function published(url: string) {
  const result = url.includes('/query/') ? { documents: [post] } : post
  return Response.json({ result, syncTags: [], ms: 1, etag: '"oak"', schemaHash: 'tree' })
}

// Run the guide's virtual files with the real server and preloader. Model
// React's zero-argument cache by clearing it between server renders.
function guide(name: string) {
  const source = readFileSync(
    new URL(`../../../../docs/framework-guides/nextjs/${name}.mdx`, import.meta.url),
    'utf8',
  )
  const request = new Map<() => unknown, unknown>()
  const cache = (make: () => unknown) => () => {
    if (!request.has(make)) request.set(make, make())
    return request.get(make)
  }
  const modules: Record<string, unknown> = {
    'server-only': {},
    '@barkpark/core': { createClient },
    '@barkpark/nextjs/server': { createBarkparkServer },
    '@barkpark/nextjs/preload': preload,
    '@/app/components/PostBody': { PostBody: () => null },
    'react/jsx-runtime': jsx,
    react: { cache },
  }
  async function run(code: string) {
    const js = ts.transpile(code, {
      target: ts.ScriptTarget.ES2022,
      module: ts.ModuleKind.CommonJS,
      jsx: ts.JsxEmit.ReactJSX,
    })
    const out: Record<string, any> = {}
    await new Function('require', 'exports', `return (async () => { ${js} })()`)(
      (id: string) => modules[id],
      out,
    )
    return out
  }
  async function example(heading: string, extra = '') {
    const section = source.split('## ' + heading + '\n')[1]!
    const [lib, page] = section
      .split('```')[1]!
      .split(/\/\/ @filename: app\/.*\n/)
      .slice(-2)
    modules['@/app/lib/barkpark'] ??= await run(lib!)
    return run(page + '\n' + extra)
  }
  return { example, request }
}

it('setup finds the requested post and renders its title', async () => {
  const page = await guide('setup').example('First Server Component fetch')
  expect(renderToStaticMarkup(await page.default(props))).toContain('<h1>Published oak</h1>')
})

it('the RSC examples read lists and individual posts', async () => {
  const data = await guide('server-components').example(
    'Fetching in an RSC',
    'export { allPosts, onlyOne, taggedGet }',
  )
  expect([data.allPosts, data.onlyOne, data.taggedGet]).toEqual([[post], post, [post]])
})

it('the streamed list renders the published title', async () => {
  const page = await guide('server-components').example(
    'Streaming with Suspense',
    'export { RecentPosts }',
  )
  expect(renderToStaticMarkup(await page.RecentPosts())).toContain('<li>Published oak</li>')
})

it('the server page renders the title above the client island', async () => {
  const page = await guide('server-components').example('Client islands')
  expect(renderToStaticMarkup(await page.default(props))).toContain('<h1>Published oak</h1>')
})

it('the preloaded page renders the published title', async () => {
  const page = await guide('preload-pattern').example('Await in the page')
  expect(renderToStaticMarkup(await page.default(props))).toContain('<h1>Published oak</h1>')
})

it('layout and page share one fetch per request and retry after a 404', async () => {
  const fetch = vi
    .fn(published)
    .mockReturnValueOnce(
      Response.json({ error: { code: 'not_found', message: 'Post not found' } }, { status: 404 }),
    )
  vi.stubGlobal('fetch', fetch)
  const { example, request } = guide('preload-pattern')
  const layout = await example('Preload from the layout')
  const page = await example('Await in the page')
  async function visit(number: number) {
    request.clear()
    await layout.default(props)
    expect(fetch).toHaveBeenCalledTimes(number)
    return page.default(props)
  }
  await expect(visit(1)).rejects.toBeInstanceOf(BarkparkNotFoundError)
  expect(fetch).toHaveBeenCalledTimes(1)
  expect(renderToStaticMarkup(await visit(2))).toContain('<h1>Published oak</h1>')
  expect(fetch).toHaveBeenCalledTimes(2)
})
