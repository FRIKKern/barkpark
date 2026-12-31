import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { runInNewContext } from 'node:vm'
import ts from 'typescript'
import { describe, expect, it } from 'vitest'

// Run the shipped route, draft preview and surface in Node. The template
// gets Next and React from the generated app, so collect JSX text here.
function postPage(root: string, draft: boolean) {
  const post = {
    _id: 'hello',
    _type: 'post',
    title: 'Hello',
    body: { blocks: [], html: '' },
    blocks: [
      { type: 'field-text', fieldName: 'excerpt', value: 'Short preview' },
      { type: 'field-text', fieldName: 'body', value: 'Edited in Studio' },
    ],
  }
  const modules: Record<string, unknown> = {
    'next/headers': { draftMode: () => ({ isEnabled: draft }) },
    '../../../lib/barkpark': { getDocBySlug: () => post },
    '../../../lib/ref': { refOf: () => undefined },
    '../../../lib/format-date': { formatDate: () => undefined },
    '@barkpark/nextjs/actions': { useOptimisticDocument: (data: unknown) => ({ data }) },
    react: { useRef: () => ({ current: null }), useEffect: () => {} },
  }
  function load(fileName: string) {
    const source = readFileSync(join(import.meta.dirname, root, fileName), 'utf8')
    const { outputText } = ts.transpileModule(source, {
      fileName,
      compilerOptions: {
        target: ts.ScriptTarget.ES2022,
        module: ts.ModuleKind.CommonJS,
        jsx: ts.JsxEmit.React,
        jsxFactory: 'element',
      },
    })
    const exports = {}
    runInNewContext(outputText, {
      exports,
      require: (id: string) =>
        id === '../../../lib/post-text' ? load('lib/post-text.ts') : modules[id],
      element: (tag: string | ((props: unknown) => string), props: unknown, ...children: unknown[]) =>
        typeof tag === 'function' ? tag(props) : children.flat().join(''),
    })
    return exports
  }
  modules['./portable-doc-surface'] = load('app/posts/[slug]/portable-doc-surface.tsx')
  modules['./draft-preview'] = load('app/posts/[slug]/draft-preview.tsx')
  const page = load('app/posts/[slug]/page.tsx') as {
    default: (props: { params: Promise<{ slug: string }> }) => Promise<string>
  }
  return page.default({ params: Promise.resolve({ slug: post._id }) })
}

describe.each(['../templates/blog-starter', '../../../../cloud/priv/templates/blog-starter'])(
  '%s',
  (root) => {
    it.each(['published page', 'draft preview'])('shows the body block in the %s', async (view) => {
      const text = await postPage(root, view === 'draft preview')
      expect(text).toContain('Edited in Studio')
      expect(text).toContain('Short preview')
      expect(text.includes('Draft preview')).toBe(view === 'draft preview')
    })
  },
)
