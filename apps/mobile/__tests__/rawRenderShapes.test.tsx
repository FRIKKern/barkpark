// The mobile leg of the RAW RENDER SHAPES lock (#28351).
//
// `BlockOps.normalize_render_shapes/1` (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, `api/priv/portable_doc/spec/raw-render-shapes.json`:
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

type Outcome = 'shows' | 'missing' | 'head' | 'body' | 'kept' | 'dropped' | 'crash'

interface Case {
  name: string
  rewrite: string
  check?: 'head' | 'items'
  sentinel: string
  raw: Record<'elixir' | 'react' | 'go' | 'mobile', Outcome>
  blocks: unknown[]
  canonical: unknown[]
}

const fixture = require('../../../api/priv/portable_doc/spec/raw-render-shapes.json') as { cases: Case[] }

const ctx: BlockCtx = { theme: light }

function isElement(node: unknown): node is ReactElement {
  return !!node && typeof node === 'object' && 'props' in (node as object) && '$$typeof' in (node as object)
}

function isBold(style: unknown): boolean {
  if (Array.isArray(style)) return style.some(isBold)
  return !!style && typeof style === 'object' && (style as { fontWeight?: unknown }).fontWeight === '700'
}

/** Every string the tree draws, and whether it sits in a bold (fontWeight 700) element. */
function strings(node: ReactNode, bold = false): { text: string; bold: boolean }[] {
  if (node === null || node === undefined || typeof node === 'boolean') return []
  if (typeof node === 'string' || typeof node === 'number') return [{ text: String(node), bold }]
  if (Array.isArray(node)) return node.flatMap((child) => strings(child as ReactNode, bold))
  if (isElement(node)) {
    const type = node.type as unknown
    const props = node.props as { children?: ReactNode; style?: unknown }
    const isClass = !!(type as { prototype?: { isReactComponent?: unknown } } | null)?.prototype?.isReactComponent
    if (typeof type === 'function' && !isClass) return strings((type as (p: unknown) => ReactNode)(props), bold)
    return strings(props.children, bold || isBold(props.style))
  }
  return []
}

const has = (parts: { text: string }[], sentinel: string) =>
  parts.map((p) => p.text).join('').toLowerCase().includes(sentinel.toLowerCase())

const rendered = (blocks: unknown[]) =>
  blocks.flatMap((block, index) => strings(renderBlockNative(block, ctx, index)))

/** What this reader does with a case, measured by its `check` (see the fixture's `contract`). */
function outcome(c: Case, blocks: unknown[]): string {
  let parts: { text: string; bold: boolean }[]
  try {
    parts = rendered(blocks)
  } catch (error) {
    if (c.check === 'items') return 'crash'
    throw error
  }
  if (c.check === 'items') {
    const stored = (c.blocks[0] as { items: unknown[] }).items.length
    const drawn = parts.filter((p) => p.text === '•').length
    if (drawn === stored) return 'kept'
    if (drawn === stored - 1) return 'dropped'
    return `${drawn} items`
  }
  if (c.check === 'head') {
    if (has(parts.filter((p) => p.bold), c.sentinel)) return 'head'
    return has(parts, c.sentinel) ? 'body' : 'missing'
  }
  return has(parts, c.sentinel) ? 'shows' : 'missing'
}

const canonicalWant = (c: Case): Outcome =>
  c.check === 'head' ? 'head' : c.check === 'items' ? 'kept' : 'shows'

describe('raw render shapes rewritten by normalize_render_shapes (shared fixture)', () => {
  const leaves = fixture.cases.filter((c) => c.rewrite === 'leaf-dialect')

  it('carries every recorded case and every outcome kind (no skip-pass)', () => {
    expect(fixture.cases.length).toBeGreaterThanOrEqual(51)
    expect(leaves.length).toBeGreaterThanOrEqual(8)
    expect(new Set(fixture.cases.filter((c) => !c.check).map((c) => c.raw.mobile))).toEqual(
      new Set(['shows', 'missing']),
    )
    expect(new Set(fixture.cases.map((c) => c.check).filter(Boolean))).toEqual(new Set(['head', 'items']))
  })

  it.each(leaves)('renders the same words and table headers for text and value in $name', (c) => {
    expect(rendered(c.blocks)).toEqual(rendered(c.canonical))
    expect(c.raw.mobile).toBe(canonicalWant(c))
  })

  for (const c of fixture.cases) {
    it(`raw: ${c.name} → ${c.raw.mobile}`, () => {
      expect(outcome(c, c.blocks)).toBe(c.raw.mobile)
    })

    it(`canonical: ${c.name} → ${canonicalWant(c)}`, () => {
      expect(outcome(c, c.canonical)).toBe(canonicalWant(c))
    })
  }
})
