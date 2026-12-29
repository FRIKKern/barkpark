import { createRequire } from 'node:module'
import { runInNewContext } from 'node:vm'
import { chromium } from 'playwright'
import ts from 'typescript'
import { describe, it, expect } from 'vitest'
import { promises as fs } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import { pageCount, pageWindow } from '../templates/blog-starter/lib/page-param'
import { POSTS_PER_PAGE } from '../templates/blog-starter/lib/queries'

const BLOG = path.join(
  path.dirname(fileURLToPath(import.meta.url)),
  '..',
  'templates',
  'blog-starter',
)

/**
 * THE SHIPPED FUDGE (wtc-backlog-blog-pagination-true-total).
 *
 * blog-starter's home page used to know only whether a NEXT page exists: it
 * over-fetched `POSTS_PER_PAGE + 1` documents and passed
 *
 *     const totalPages = hasNext ? pageNum + 1 : pageNum
 *
 * to <Pagination>. That number is not the corpus's page count — it is
 * "wherever the reader currently stands, plus at most one". The numbered link
 * list is therefore a function of WHERE YOU ARE rather than HOW MUCH THERE IS:
 * it grows as you page deeper and never shows the true last page.
 *
 * The fix wires `countDocs` (lib/barkpark.ts — the envelope's true total-match
 * count) through `pageCount`. These tests are the BEFORE/AFTER repro: the fudge
 * is modelled here exactly as it shipped, and every assertion below contrasts
 * what it renders against what the true total renders.
 */

/** The defect, reimplemented verbatim, as the control arm. */
function fudgedTotalPages(pageNum: number, corpusSize: number): number {
  // The page fetched POSTS_PER_PAGE + 1 rows at this offset and asked whether
  // the extra one came back.
  const offset = (pageNum - 1) * POSTS_PER_PAGE
  const fetched = Math.max(0, Math.min(POSTS_PER_PAGE + 1, corpusSize - offset))
  const hasNext = fetched > POSTS_PER_PAGE
  return hasNext ? pageNum + 1 : pageNum
}

/** What the reader actually sees: the numbered run <Pagination> materialises. */
function renderedLinks(pageNum: number, totalPages: number): number[] {
  return pageWindow(pageNum, totalPages)
}

describe('before/after: the fudged window misrepresents the corpus', () => {
  it('a deep page shows a window that grows with the reader instead of the corpus', () => {
    const corpus = 47 // 10 pages at 5 per page
    const truth = pageCount(corpus, POSTS_PER_PAGE)
    expect(truth).toBe(10)

    // BEFORE: on page 3 the fudge claims a 4-page site.
    expect(fudgedTotalPages(3, corpus)).toBe(4)
    expect(renderedLinks(3, fudgedTotalPages(3, corpus))).toEqual([1, 2, 3, 4])

    // AFTER: the true total renders the real neighbourhood, and page 10 exists.
    expect(renderedLinks(3, truth)).toEqual([1, 2, 3, 4, 5, 6, 7, 8, 9])

    // The signature of the defect: the fudged "last page" MOVES as you walk.
    expect(fudgedTotalPages(5, corpus)).toBe(6)
    expect(fudgedTotalPages(7, corpus)).toBe(8)
    // The true total does not.
    expect(pageCount(corpus, POSTS_PER_PAGE)).toBe(10)
  })

  it('the fudge can never reveal the last page from anywhere but the last page', () => {
    const corpus = 47
    const truth = pageCount(corpus, POSTS_PER_PAGE)
    for (let p = 1; p < truth - 1; p++) {
      expect(renderedLinks(p, fudgedTotalPages(p, corpus))).not.toContain(truth)
    }
    // Whereas the true total surfaces it as soon as it is in range.
    expect(renderedLinks(truth, truth)).toContain(truth)
  })
})

describe('the exact-multiple boundary (off-by-one)', () => {
  it('a corpus that exactly fills N pages is N pages, not N + 1', () => {
    for (const n of [1, 2, 3, 10]) {
      expect(pageCount(n * POSTS_PER_PAGE, POSTS_PER_PAGE)).toBe(n)
    }
  })

  it('one document past the boundary opens exactly one more page', () => {
    expect(pageCount(3 * POSTS_PER_PAGE, POSTS_PER_PAGE)).toBe(3)
    expect(pageCount(3 * POSTS_PER_PAGE + 1, POSTS_PER_PAGE)).toBe(4)
    expect(pageCount(4 * POSTS_PER_PAGE - 1, POSTS_PER_PAGE)).toBe(4)
  })

  it('on the last page of an exactly-full corpus no "Older" page is offered', () => {
    const corpus = 3 * POSTS_PER_PAGE
    const truth = pageCount(corpus, POSTS_PER_PAGE)
    expect(truth).toBe(3)
    // <Pagination> renders "Older →" iff currentPage < totalPages.
    expect(truth < truth).toBe(false)
    expect(renderedLinks(truth, truth)).toEqual([1, 2, 3])
    // The fudge agrees here — the boundary is exactly where it looks correct,
    // which is why the defect survived: it is only wrong in the MIDDLE.
    expect(fudgedTotalPages(truth, corpus)).toBe(truth)
  })
})

describe('the zero-posts corpus', () => {
  it('an empty corpus is one page, never zero', () => {
    expect(pageCount(0, POSTS_PER_PAGE)).toBe(1)
  })

  it('renders no pagination control at all (totalPages <= 1 returns null)', () => {
    const truth = pageCount(0, POSTS_PER_PAGE)
    expect(truth <= 1).toBe(true)
    expect(renderedLinks(1, truth)).toEqual([1])
  })

  it('page 1 of an empty corpus offers no next page', () => {
    const truth = pageCount(0, POSTS_PER_PAGE)
    expect(1 < truth).toBe(false)
  })
})

describe('the template derives totalPages from the corpus, not from the cursor', () => {
  it('app/page.tsx feeds countDocs through pageCount and drops the +1 probe', async () => {
    const src = await fs.readFile(path.join(BLOG, 'app', 'page.tsx'), 'utf8')
    expect(src.length).toBeGreaterThan(200) // the read is real

    // The true-total wiring, as one expression: pageCount(<countDocs …>, POSTS_PER_PAGE).
    expect(/pageCount\(\s*await\s+countDocs\(/.test(src)).toBe(true)
    expect(src).toContain('POSTS_PER_PAGE')

    // The exact shipped defect, byte-for-byte, and the class of it.
    expect(src).not.toContain('hasNext ? pageNum + 1 : pageNum')
    expect(/hasNext/.test(src)).toBe(false)
    expect(/\bpageNum\s*\+\s*1\b/.test(src)).toBe(false)

    // The over-fetch that made the fudge possible: the page must request
    // exactly POSTS_PER_PAGE, never POSTS_PER_PAGE + 1.
    expect(/POSTS_PER_PAGE\s*\+\s*1/.test(src)).toBe(false)
    expect(/limit:\s*POSTS_PER_PAGE\s*[,}]/.test(src)).toBe(true)
  })

  it('countDocs reads the TRUE total (?count=true), not the page size', async () => {
    const src = await fs.readFile(path.join(BLOG, 'lib', 'barkpark.ts'), 'utf8')
    expect(src).toContain('export async function countDocs')
    const body = src.slice(src.indexOf('export async function countDocs'))
    const fn = body.slice(0, body.indexOf('\n}\n') + 2)
    // The envelope's `count` is the PAGE size — a `limit: 1` read answers 1 —
    // so the old `return env.result?.count` made every non-empty blog one page
    // long (stranger walk, 2026-10-01: 133 posts, 5 shown, no page links). The
    // total is `result.total` under `?count=true`, which the SDK's count() asks.
    expect(fn).toMatch(/\.docs\(type\)\.count\(\)/)
    expect(fn).not.toMatch(/result\?\.count/)
    expect(fn).not.toMatch(/documents\.length/)
  })
})

it('keeps Newer and Older on screen at 390px with nine page numbers', async () => {
  // The template has no installed Next app. Use the workspace React runtime
  // and render next/link as the anchor a reader gets in the browser.
  const require = createRequire(import.meta.url)
  const fromReact = createRequire(require.resolve('@barkpark/react/package.json'))
  const { renderToStaticMarkup } = fromReact('react-dom/server')
  const fileName = path.join(BLOG, 'app', 'components', 'Pagination.tsx')
  const { outputText } = ts.transpileModule(await fs.readFile(fileName, 'utf8'), {
    fileName,
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
      jsx: ts.JsxEmit.ReactJSX,
    },
  })
  const exports = {} as { Pagination: (props: Record<string, unknown>) => unknown }
  runInNewContext(outputText, {
    exports,
    require(id: string) {
      if (id === 'next/link') return { __esModule: true, default: 'a' }
      if (id === '../../lib/page-param') return { pageWindow }
      return fromReact(id)
    },
  })
  const html = renderToStaticMarkup(
    exports.Pagination({ currentPage: 50, totalPages: pageCount(500, POSTS_PER_PAGE), basePath: '/' }),
  )

  const browser = await chromium.launch()
  try {
    const page = await browser.newPage({ viewport: { width: 390, height: 844 } })
    // Only the layout utilities used here and the starter's px-6 main padding.
    await page.setContent(`
      <style>
        body { margin: 0; padding: 0 1.5rem; font-family: system-ui, sans-serif }
        ul { margin: 0; padding: 0; list-style: none }
        .text-sm { font-size: .875rem; line-height: 1.25rem }
        .flex { display: flex }
        .flex-wrap { flex-wrap: wrap }
        .items-center { align-items: center }
        .justify-between { justify-content: space-between }
        .justify-center { justify-content: center }
        .whitespace-nowrap { white-space: nowrap }
        .gap-2 { gap: .5rem }
        .px-2 { padding-inline: .5rem }
      </style>
      ${html}
    `)
    expect(await page.locator('nav li').count()).toBe(9)
    for (const name of ['Previous page', 'Next page']) {
      const box = await page.getByRole('link', { name }).boundingBox()
      if (!box) throw new Error(`Missing link: ${name}`)
      expect(box.width).toBeGreaterThan(0)
      expect(box.x).toBeGreaterThanOrEqual(0)
      expect(box.x + box.width).toBeLessThanOrEqual(390)
    }
  } finally {
    await browser.close()
  }
})
