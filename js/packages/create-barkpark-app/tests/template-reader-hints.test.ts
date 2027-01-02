import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import ts from 'typescript'
import { describe, expect, it } from 'vitest'
import { formatDate } from '../templates/_shared/lib/format-date'
import { slugOf } from '../templates/_shared/lib/slug'
import { pageCount, resolvePageParam } from '../templates/blog-starter/lib/page-param'
import { POSTS_PER_PAGE } from '../templates/blog-starter/lib/queries'

const post = { _id: 'post-1', title: 'First snow' }
const home = { _id: 'home', title: 'Mountain news' }

// Run each page with fixture data. Collect JSX children as text without installing Next.
function pageText(
  file: URL,
  page: { title: string; subtitle?: string } | null,
  posts: typeof post[],
): Promise<string> {
  const { outputText } = ts.transpileModule(readFileSync(file, 'utf8'), {
    fileName: 'page.tsx',
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
      jsx: ts.JsxEmit.React,
      jsxFactory: 'text',
    },
  })
  const data = { getDoc: () => page, getDocs: () => posts, countDocs: () => posts.length }
  const modules: Record<string, unknown> = {
    '../lib/barkpark': data,
    '../../lib/barkpark': data,
    '../lib/slug': { slugOf },
    '../lib/format-date': { formatDate },
    '../lib/page-param': { pageCount, resolvePageParam },
    '../lib/queries': { POSTS_PER_PAGE },
  }
  return runInNewContext(outputText + '\nexports.default({ searchParams: Promise.resolve({}) })', {
    exports: {},
    require: (name: string) => modules[name] ?? {},
    text: (_tag: unknown, _props: unknown, ...children: unknown[]) => children.flat().join(''),
  })
}

describe.each(['../templates/', '../../../../cloud/priv/templates/'])('%s', (root) => {
  const templates = new URL(root, import.meta.url)
  const website = new URL('website-starter/app/', templates)

  it('shows the blog page number and published post without setup instructions', async () => {
    const text = await pageText(new URL('blog-starter/app/page.tsx', templates), null, [post])
    expect(text).toContain('Page 1')
    expect(text).toContain(post.title)
    expect(text).not.toContain('pnpm seed')
  })

  it.each([
    { page: home, posts: [], expected: home.title },
    { page: null, posts: [post], expected: post.title },
    { page: { ...home, subtitle: 'Local stories' }, posts: [], expected: 'Local stories' },
  ])('shows "$expected" without setup instructions', async ({ page, posts, expected }) => {
    const text = await pageText(new URL('page.tsx', website), page, posts)
    expect(text).toContain(expected)
    expect(text).not.toContain('pnpm seed')
  })

  it.each(['about', 'pricing'])('keeps a missing %s page reader-facing', async (route) => {
    const text = await pageText(new URL(route + '/page.tsx', website), null, [post])
    expect(text).toContain('page not found')
    expect(text).not.toContain('pnpm seed')
  })
})
