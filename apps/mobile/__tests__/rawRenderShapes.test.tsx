// The mobile leg of the RAW RENDER SHAPES lock (#28351).
//
// `BlockOps.normalize_render_shapes/1` (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, `api/test/support/fixtures/raw-render-shapes.json`:
//
//   Elixir  Render.render_blocks/1   api/test/barkpark/portable_doc/render/raw_render_shapes_test.exs
//   React   renderPortableDocument   js/packages/react/tests/raw-render-shapes.parity.test.ts
//   Go      pdrender RenderDoc       internal/pdrender/raw_render_shapes_test.go
//   mobile  renderBlockNative        tested HERE
//
// The reader screen renders each top-level block as its own row with
// `renderBlockNative(block, ctx, index)`. Block renderers are hook-free, so the
// walk below calls function components directly instead of mounting a host.
import type { ReactElement, ReactNode } from 'react'

import { renderBlockNative, type BlockCtx } from '../src/papers/portabledoc/blocks'
import { light } from '../src/ui/theme'

// The webview TurboModule trap: MermaidIsland reaches react-native-webview
// through the registry barrel, which jest cannot resolve natively.
jest.mock('react-native-webview', () => ({ WebView: () => null }))

type Outcome = 'shows' | 'missing'

interface Case {
  name: string
  sentinel: string
  raw: Record<'elixir' | 'react' | 'go' | 'mobile', Outcome>
  blocks: unknown[]
  canonical: unknown[]
}

const fixture = require('../../../api/test/support/fixtures/raw-render-shapes.json') as { cases: Case[] }

const ctx: BlockCtx = { theme: light }

function isElement(node: unknown): node is ReactElement {
  return !!node && typeof node === 'object' && 'props' in (node as object) && '$$typeof' in (node as object)
}

function text(node: ReactNode): string {
  if (node === null || node === undefined || typeof node === 'boolean') return ''
  if (typeof node === 'string' || typeof node === 'number') return String(node)
  if (Array.isArray(node)) return node.map((child) => text(child as ReactNode)).join('')
  if (isElement(node)) {
    const type = node.type as unknown
    const isClass = !!(type as { prototype?: { isReactComponent?: unknown } } | null)?.prototype?.isReactComponent
    if (typeof type === 'function' && !isClass) return text((type as (props: unknown) => ReactNode)(node.props))
    return text((node.props as { children?: ReactNode }).children)
  }
  return ''
}

/** Case-insensitive like every leg: the Go reader uppercases table heads. */
function outcome(blocks: unknown[], sentinel: string): Outcome {
  const visible = blocks.map((block, index) => text(renderBlockNative(block, ctx, index))).join('\n')
  return visible.toLowerCase().includes(sentinel.toLowerCase()) ? 'shows' : 'missing'
}

describe('raw render shapes rewritten by normalize_render_shapes (shared fixture)', () => {
  it('carries every recorded case and both outcomes (no skip-pass)', () => {
    expect(fixture.cases.length).toBeGreaterThanOrEqual(40)
    expect(new Set(fixture.cases.map((c) => c.raw.mobile))).toEqual(new Set(['shows', 'missing']))
  })

  for (const c of fixture.cases) {
    it(`raw: ${c.name} → ${c.raw.mobile}`, () => {
      expect(outcome(c.blocks, c.sentinel)).toBe(c.raw.mobile)
    })

    it(`canonical: ${c.name} → shows`, () => {
      expect(outcome(c.canonical, c.sentinel)).toBe('shows')
    })
  }
})
