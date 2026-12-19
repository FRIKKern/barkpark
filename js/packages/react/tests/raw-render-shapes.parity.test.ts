// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The React leg of the RAW RENDER SHAPES lock (#28351).
//
// `BlockOps.normalize_render_shapes/1` (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, `api/priv/portable_doc/spec/raw-render-shapes.json`:
//
//   Elixir  Render.render_blocks/1   api/test/barkpark/portable_doc/render/raw_render_shapes_test.exs
//   React   renderPortableDocument   tested HERE
//   Go      pdrender RenderDoc       internal/pdrender/raw_render_shapes_test.go
//   mobile  renderBlockNative        apps/mobile/__tests__/rawRenderShapes.test.tsx
//
// The Elixir leg also proves each `canonical` is what the function returns.
import { describe, expect, it } from 'vitest'
import { readFileSync } from 'node:fs'
import { renderPortableDocument } from '../src'

type Outcome = 'shows' | 'missing' | 'head' | 'body' | 'kept' | 'dropped' | 'crash'
type Check = 'head' | 'items'

interface Case {
  name: string
  check?: Check
  sentinel: string
  raw: Record<'elixir' | 'react' | 'go' | 'mobile', Outcome>
  blocks: unknown[]
  canonical: unknown[]
}

const FIXTURE_URL = new URL(
  '../../../../api/priv/portable_doc/spec/raw-render-shapes.json',
  import.meta.url,
)
const fixture = JSON.parse(readFileSync(FIXTURE_URL, 'utf8')) as { cases: Case[] }

/** The visible text of the HTML, compared case-insensitively like every leg. */
const strip = (html: string) =>
  html
    .replace(/<[^>]*>/g, '')
    .replace(/&quot;/g, '"')
    .replace(/&#x27;|&#39;/g, "'")
    .replace(/&amp;/g, '&')

const shows = (html: string, sentinel: string) =>
  strip(html).toLowerCase().includes(sentinel.toLowerCase())

/** What this reader does with a case, measured by its `check` (see the fixture's `contract`). */
function outcome(c: Case, blocks: unknown[]): Outcome | string {
  if (c.check === 'items') {
    let html: string
    try {
      html = renderPortableDocument(blocks as never)
    } catch {
      return 'crash'
    }
    const stored = (c.blocks[0] as { items: unknown[] }).items.length
    const drawn = (html.match(/<li[\s>]/g) ?? []).length
    if (drawn === stored) return 'kept'
    if (drawn === stored - 1) return 'dropped'
    return `${drawn} items`
  }
  const html = renderPortableDocument(blocks as never)
  if (c.check === 'head') {
    const heads = (html.match(/<th[\s>][\s\S]*?<\/th>/g) ?? []).join('')
    if (shows(heads, c.sentinel)) return 'head'
    return shows(html, c.sentinel) ? 'body' : 'missing'
  }
  return shows(html, c.sentinel) ? 'shows' : 'missing'
}

const canonicalWant = (c: Case): Outcome =>
  c.check === 'head' ? 'head' : c.check === 'items' ? 'kept' : 'shows'

describe('raw render shapes rewritten by normalize_render_shapes (shared fixture)', () => {
  it('carries every recorded case and every outcome kind (no skip-pass)', () => {
    expect(fixture.cases.length).toBeGreaterThanOrEqual(51)
    const outcomes = new Set(fixture.cases.filter((c) => !c.check).map((c) => c.raw.react))
    expect(outcomes).toEqual(new Set(['shows', 'missing']))
    expect(new Set(fixture.cases.map((c) => c.check).filter(Boolean))).toEqual(new Set(['head', 'items']))
  })

  for (const c of fixture.cases) {
    it(`raw: ${c.name} → ${c.raw.react}`, () => {
      expect(outcome(c, c.blocks)).toBe(c.raw.react)
    })

    it(`canonical: ${c.name} → ${canonicalWant(c)}`, () => {
      expect(outcome(c, c.canonical)).toBe(canonicalWant(c))
    })
  }
})
