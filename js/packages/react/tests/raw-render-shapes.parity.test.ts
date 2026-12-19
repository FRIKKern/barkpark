// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The React leg of the RAW RENDER SHAPES lock (#28351).
//
// `BlockOps.normalize_render_shapes/1` (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, `api/test/support/fixtures/raw-render-shapes.json`:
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

type Outcome = 'shows' | 'missing'

interface Case {
  name: string
  sentinel: string
  raw: Record<'elixir' | 'react' | 'go' | 'mobile', Outcome>
  blocks: unknown[]
  canonical: unknown[]
}

const FIXTURE_URL = new URL(
  '../../../../api/test/support/fixtures/raw-render-shapes.json',
  import.meta.url,
)
const fixture = JSON.parse(readFileSync(FIXTURE_URL, 'utf8')) as { cases: Case[] }

/** The visible text of the HTML, compared case-insensitively like every leg. */
const visible = (blocks: unknown[]) =>
  renderPortableDocument(blocks as never)
    .replace(/<[^>]*>/g, '')
    .replace(/&quot;/g, '"')
    .replace(/&#x27;|&#39;/g, "'")
    .replace(/&amp;/g, '&')

const outcome = (blocks: unknown[], sentinel: string): Outcome =>
  visible(blocks).toLowerCase().includes(sentinel.toLowerCase()) ? 'shows' : 'missing'

describe('raw render shapes rewritten by normalize_render_shapes (shared fixture)', () => {
  it('carries every recorded case and both outcomes (no skip-pass)', () => {
    expect(fixture.cases.length).toBeGreaterThanOrEqual(40)
    const outcomes = new Set(fixture.cases.map((c) => c.raw.react))
    expect(outcomes).toEqual(new Set(['shows', 'missing']))
  })

  for (const c of fixture.cases) {
    it(`raw: ${c.name} → ${c.raw.react}`, () => {
      expect(outcome(c.blocks, c.sentinel)).toBe(c.raw.react)
    })

    it(`canonical: ${c.name} → shows`, () => {
      expect(outcome(c.canonical, c.sentinel)).toBe('shows')
    })
  }
})
