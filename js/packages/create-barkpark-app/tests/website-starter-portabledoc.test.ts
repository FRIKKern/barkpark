import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { runInNewContext } from 'node:vm'
import ts from 'typescript'
import { describe, expect, it } from 'vitest'
import { renderPortableDocument } from '@barkpark/react'
import { slugOf } from '../templates/_shared/lib/slug'

/**
 * WEBSITE-STARTER PORTABLEDOC ARM (row rpu-backlog-website-starter-migrate).
 *
 * website-starter is the DEFAULT `create-barkpark-app` template. Its home,
 * about, posts/[slug] and pricing pages use the canonical PortableDoc
 * renderer (`@barkpark/react`'s `renderPortableDocument`, mounted through the
 * one shared `app/portable-doc-surface.tsx` island, which drives
 * `@barkpark/react/client`'s `hydratePortableDoc`). blog-starter's equivalent
 * proof is `showcase-content.test.ts` + the `@barkpark/blog-hydration-parity`
 * browser package; website-starter shipped with NO arm at all, so a revert to
 * PortableText was machine-invisible. This file is that arm.
 *
 * It is OFFLINE and dependency-free (node env, no new devDeps, no lockfile
 * touch). It has three kinds of assertion, deliberately:
 *
 *   1. SOURCE SHAPE — each page routes its body through `PortableDocSurface`
 *      and carries no PortableText import/element. Reds the moment a page is
 *      reverted.
 *   2. RENDER, FIXTURE-SOURCED — the expected HTML is READ FROM
 *      `@barkpark/react`'s pd-golden parity fixture (the frozen output of the
 *      real Elixir emitter), never hand-copied from the implementation, so the
 *      expectation cannot drift into a tautology.
 *   3. DISCRIMINATION CONTROL — the same renderer fed a LEGACY PortableText
 *      block emits none of that block's text. That is what makes (2)
 *      protective: if the seed or a page regressed to the Sanity grammar, the
 *      canonical renderer would render nothing, and (2) would red.
 */

const HERE = dirname(fileURLToPath(import.meta.url))
const TEMPLATE = join(HERE, '..', 'templates', 'website-starter')
const GOLDEN = join(
  HERE,
  '..',
  '..',
  'react',
  'tests',
  'fixtures',
  'pd-golden',
  'paragraph.golden.json',
)

/** The rich text pages, keyed by the field each renders. */
const PAGES: { label: string; file: string; field: string }[] = [
  { label: 'home', file: join('app', 'page.tsx'), field: 'body' },
  { label: 'about', file: join('app', 'about', 'page.tsx'), field: 'body' },
  { label: 'pricing', file: join('app', 'pricing', 'page.tsx'), field: 'body' },
  {
    label: 'posts/[slug]',
    file: join('app', 'posts', '[slug]', 'page.tsx'),
    field: 'content',
  },
]

function read(rel: string): string {
  return readFileSync(join(TEMPLATE, rel), 'utf8')
}

/**
 * Strip `//` and block comments. The migrated pages each carry a prose comment
 * containing the word "PortableText" (". . . NOT Sanity PortableText."), so a
 * naive grep for the word would fire on the CORRECT state. The detector below
 * looks at code only — and `discriminates against its own comment` asserts
 * exactly that.
 */
function stripComments(src: string): string {
  return src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\n]*/g, '')
}

/** A live PortableText usage: an import from the package, or a `<PortableText` element. */
function usesPortableText(src: string): boolean {
  const code = stripComments(src)
  return (
    /from\s+['"]@portabletext\/[^'"]+['"]/.test(code) ||
    /<PortableText[\s/>]/.test(code)
  )
}

interface Golden {
  type: string
  input: { type: string; content?: { type: string; value?: string }[] }
  expectedHtml: string
}
const golden = JSON.parse(readFileSync(GOLDEN, 'utf8')) as Golden

function transpile(fileName: string): string {
  return ts.transpileModule(read(join('app', fileName)), {
    fileName,
    compilerOptions: {
      target: ts.ScriptTarget.ES2022,
      module: ts.ModuleKind.CommonJS,
      jsx: ts.JsxEmit.React,
      jsxFactory: 'element',
    },
  }).outputText
}

// Run the shipped page and surface without Next. Preserve divs so even a
// surface whose renderer emits no text is visible to the assertions.
async function homeText(home: unknown): Promise<string> {
  const surface = {}
  const modules: Record<string, unknown> = {
    'next/link': { default: 'a' },
    '../lib/barkpark': {
      getDoc: (type: string, id: string) =>
        Promise.resolve(type === 'page' && id === 'home' ? home : null),
      getDocs: () => Promise.resolve([{ _id: 'post-1', title: 'First post' }]),
    },
    '../lib/slug': { slugOf },
    '@barkpark/react/paper-surface.css': {},
    './portable-doc-surface': surface,
    react: { useRef: () => ({ current: null }), useEffect: () => {} },
    '@barkpark/react': { renderPortableDocument },
    '@barkpark/react/client': {},
  }
  const context = {
    require: (id: string) => modules[id],
    element: (
      tag: string | ((props: unknown) => unknown),
      props: { dangerouslySetInnerHTML?: { __html: string } } | null,
      ...children: unknown[]
    ) => {
      if (typeof tag === 'function') return tag(props)
      const content = props?.dangerouslySetInnerHTML?.__html ?? children.flat().join('')
      return tag === 'div' ? `<div>${content}</div>` : content
    },
  }
  runInNewContext(transpile('portable-doc-surface.tsx'), { ...context, exports: surface })
  const page = {} as { default: () => Promise<string> }
  runInNewContext(transpile('page.tsx'), { ...context, exports: page })
  return page.default()
}

describe('website-starter: richText pages render via canonical PortableDoc', () => {
  it.each(['page.tsx', 'portable-doc-surface.tsx'])('ships the same %s in Cloud', (file) => {
    const cloud = join(HERE, '../../../../cloud/priv/templates/website-starter/app', file)
    expect(readFileSync(cloud, 'utf8')).toBe(read(join('app', file)))
  })

  it.each([
    { label: 'direct', body: [golden.input] },
    { label: 'wrapped', body: { blocks: [golden.input] } },
    { label: 'Studio', body: { blocks: [golden.input], html: '<p>Stored HTML</p>' } },
  ])('shows $label blocks between the introduction and the latest posts', async ({ body }) => {
    const text = await homeText({ title: 'News', subtitle: 'Today', body })
    expect(text).toBe(`<div>NewsToday<div>${golden.expectedHtml}</div>Latest postsFirst post</div>`)
  })

  it.each([
    { label: 'missing', body: undefined },
    { label: 'null', body: null },
    { label: 'empty list', body: [] },
    { label: 'empty Studio body', body: { blocks: [], html: '<p>Stored HTML</p>' } },
    { label: 'blank paragraph', body: [{ type: 'paragraph', content: [] }] },
    { label: 'Classic HTML', body: '<p>Classic text</p>' },
  ])('omits the home body container for $label', async ({ body }) => {
    const text = await homeText({ title: 'News', subtitle: 'Today', body })
    expect(text).toBe('<div>NewsTodayLatest postsFirst post</div>')
  })

  it('keeps the latest posts when the home page is missing', async () => {
    expect(await homeText(null)).toContain('Latest postsFirst post')
  })

  it.each(PAGES)(
    '$label routes its $field through the shared PortableDocSurface island',
    ({ label, file, field }) => {
      const src = read(file)
      const code = stripComments(src)
      // The island, imported from the ONE shared surface (not a per-page fork).
      expect(code).toMatch(
        /import\s*\{\s*PortableDocSurface\s*\}\s*from\s*['"][^'"]*portable-doc-surface['"]/,
      )
      // The home page unwraps the field first. The render cases above check its value.
      const source = label === 'home' ? 'blocks' : `[A-Za-z]+\\.${field}`
      expect(code).toMatch(new RegExp(`<PortableDocSurface\\s+blocks=\\{${source}\\}`))
      // The field is typed as the canonical block array, not PortableText spans.
      expect(code).toMatch(new RegExp(`${field}\\?:\\s*Block\\[\\]`))
      expect(code).toMatch(/import\s+type\s*\{\s*Block\s*\}\s*from\s*['"]@barkpark\/react['"]/)
      // And the canonical skin ships with it.
      expect(code).toContain("@barkpark/react/paper-surface.css")
    },
  )

  it.each(PAGES)('$label imports no PortableText renderer', ({ file }) => {
    expect(usesPortableText(read(file))).toBe(false)
  })

  it('the shared island server-renders via renderPortableDocument and hydrates via /client', () => {
    const code = stripComments(read(join('app', 'portable-doc-surface.tsx')))
    expect(code).toMatch(
      /import\s*\{[^}]*renderPortableDocument[^}]*\}\s*from\s*['"]@barkpark\/react['"]/,
    )
    expect(code).toMatch(
      /import\s*\{\s*hydratePortableDoc\s*\}\s*from\s*['"]@barkpark\/react\/client['"]/,
    )
    expect(code).toContain('hydratePortableDoc(ref.current)')
  })

  it.each([
    { label: 'page', file: join('schemas', 'page.ts'), field: 'body' },
    { label: 'post', file: join('schemas', 'post.ts'), field: 'content' },
  ])('$label schema keeps $field as a canonical richText body surface', ({ file, field }) => {
    const code = stripComments(read(file))
    expect(code).toMatch(
      new RegExp(`name:\\s*'${field}',\\s*type:\\s*'richText',\\s*surface:\\s*'body'`),
    )
  })
})

describe('website-starter: the renderer the pages import emits the canonical shape', () => {
  it('reproduces the pd-golden paragraph fixture byte-for-byte (expectation READ, never hand-copied)', () => {
    // `golden.expectedHtml` is the frozen output of the real Elixir emitter,
    // generated by `mix barkpark.portable_doc.gen_pd_parity`. Nothing here is
    // transcribed from the JS implementation.
    expect(renderPortableDocument([golden.input as never])).toBe(golden.expectedHtml)
  })

  it('the seed authors the same type-keyed grammar the fixture uses', () => {
    const seed = stripComments(read(join('seeds', 'seed.ts')))
    const blockType = golden.input.type // 'paragraph', from the fixture
    const leafType = golden.input.content?.[0]?.type // 'text', from the fixture
    expect(blockType).toBeTruthy()
    expect(leafType).toBeTruthy()
    expect(seed).toMatch(new RegExp(`type:\\s*'${blockType}'`))
    expect(seed).toMatch(new RegExp(`type:\\s*'${leafType}'`))
    // The Sanity grammar the migration removed must not come back with it.
    expect(seed).not.toMatch(/_type:\s*'block'/)
    expect(seed).not.toMatch(/_type:\s*'span'/)
  })
})

describe('controls — the assertions above discriminate', () => {
  it('the canonical renderer renders NOTHING from a legacy PortableText block', () => {
    // This is why the fixture assertion is protective rather than decorative:
    // had the pages/seed stayed on the Sanity grammar, this is what the
    // canonical renderer would have produced for their bodies.
    const legacy = {
      _type: 'block',
      style: 'normal',
      children: [{ _type: 'span', text: 'legacy portable text body' }],
    }
    const html = renderPortableDocument([legacy as never])
    expect(html).not.toContain('legacy portable text body')
  })

  it('the PortableText detector discriminates: it ignores the prose comment but catches a real import', () => {
    // The migrated pages DO contain the word in a comment. A detector that
    // fired on the word would be red on the correct state (and so useless);
    // one that never fires would be quiet on the reverted state (and so
    // vacuous). Both directions, on real page source.
    const about = PAGES.find((p) => p.label === 'about')
    expect(about).toBeDefined()
    const correct = read(about!.file)
    expect(correct).toContain('PortableText') // the comment is genuinely there
    expect(usesPortableText(correct)).toBe(false) // and is correctly ignored

    const reverted = correct
      .replace(
        /import \{ PortableDocSurface \}.*\n/,
        "import { PortableText } from '@portabletext/react'\n",
      )
      .replace(/<PortableDocSurface blocks=\{page\.body\} \/>/, '<PortableText value={page.body} />')
    expect(usesPortableText(reverted)).toBe(true)
  })
})
