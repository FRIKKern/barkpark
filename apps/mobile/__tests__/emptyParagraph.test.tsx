// An empty paragraph renders NOTHING on mobile, as it does on web, email, CLI,
// TUI and @barkpark/react (#36585). Before, core-prose painted an empty <Text>
// with 6 pt margins: a blank gap at the top, a doubled gap between blocks and a
// blank strip as the only block.
//
// The emptiness test is a mirror of @barkpark/react's (blocks/core.ts
// isBlankParagraphRun). The parity block below runs every case through the
// built package too, so the two cannot drift apart unnoticed.
import type { ReactElement, ReactNode } from 'react'

import { renderPortableDocument } from '@barkpark/react'

import { renderBlockNative, type BlockCtx } from '../src/papers/portabledoc/blocks'
import { isBlankParagraphRun } from '../src/papers/portabledoc/model'
import { light } from '../src/ui/theme'

// The webview TurboModule trap: MermaidIsland reaches react-native-webview
// through the registry barrel, which jest cannot resolve natively.
jest.mock('react-native-webview', () => ({ WebView: () => null }))

const paper: BlockCtx = { theme: light }
const chat: BlockCtx = { theme: light, register: 'chat' }

function isElement(node: unknown): node is ReactElement {
  return !!node && typeof node === 'object' && 'props' in (node as object) && '$$typeof' in (node as object)
}

function text(node: ReactNode): string {
  if (node === null || node === undefined || typeof node === 'boolean') return ''
  if (typeof node === 'string' || typeof node === 'number') return String(node)
  if (Array.isArray(node)) return node.map((child) => text(child as ReactNode)).join('')
  if (isElement(node)) return text((node.props as { children?: ReactNode }).children)
  return ''
}

/** The reader screen's FlatList renders each top-level block as its own row,
 * `renderBlockNative(item, ctx, index)`. This is that list, minus the host. */
function rows(blocks: unknown[], ctx: BlockCtx = paper): ReactNode[] {
  return blocks.map((b, i) => renderBlockNative(b, ctx, i))
}

const leaf = (value: string, extra: Record<string, unknown> = {}) => ({ type: 'text', value, ...extra })
const para = (words: string) => ({ type: 'paragraph', content: [leaf(words)] })

// Every shape of an empty paragraph the reader can meet.
const EMPTY: Record<string, Record<string, unknown>> = {
  'no content, no text': { type: 'paragraph' },
  'content: []': { type: 'paragraph', content: [] },
  "text: ''": { type: 'paragraph', text: '' },
  'whitespace text': { type: 'paragraph', text: ' \n\t ' },
  'one empty leaf': { type: 'paragraph', content: [leaf('')] },
  'whitespace leaves': { type: 'paragraph', content: [leaf('  '), leaf('\n')] },
  'a leaf with no value': { type: 'paragraph', content: [{ type: 'text' }] },
  'null and boolean nodes': { type: 'paragraph', content: [null, false] },
  'a shallow-flattened blank run': { type: 'paragraph', content: [[leaf(' ')]] },
  'empty marks are no marks': { type: 'paragraph', content: [leaf(' ', { marks: [] })] },
}

// Block-level keys that NO reader draws on a paragraph: web (compose.ex
// paragraph_inline), CLI/TUI (pdrender proseContent) and React (paragraphInline)
// read inline `content`, else flat `text`, and nothing else. With no inline
// prose these are as empty as the rest, and React drops them, so mobile does
// too. Keeping one would only bring back the blank gap. Prose stored under a
// block-level `value` is invisible on EVERY reader today; that is a write-side
// shape (the ingest dialect), not something one reader can fix alone.
const KEYED_BUT_EMPTY: Record<string, Record<string, unknown>> = {
  'a field binding': { type: 'paragraph', field: 'summary', content: [] },
  'a role': { type: 'paragraph', role: 'lead' },
  'a lock': { type: 'paragraph', locked: true, content: [] },
  'block-level value': { type: 'paragraph', value: 'stored beside content' },
  'block-level children': { type: 'paragraph', children: [{ type: 'text', value: 'x' }] },
}

// Paragraphs that hold something. Each must still render.
const FILLED: Record<string, { block: Record<string, unknown>; shows: string }> = {
  'prose in a leaf under value': { block: para('Hello'), shows: 'Hello' },
  'prose in flat text': { block: { type: 'paragraph', text: 'Flat' }, shows: 'Flat' },
  'a number in flat text': { block: { type: 'paragraph', text: 7 }, shows: '7' },
  'a number node': { block: { type: 'paragraph', content: [42] }, shows: '42' },
  'a link with children': {
    block: {
      type: 'paragraph',
      content: [{ type: 'link', href: 'https://example.test', children: [leaf('a link')] }],
    },
    shows: 'a link',
  },
  'a bare string node': { block: { type: 'paragraph', content: ['raw'] }, shows: 'raw' },
  'prose beside a blank leaf': { block: { type: 'paragraph', content: [leaf(' '), leaf('after')] }, shows: ' after' },
  // Authored, even with no visible glyph: a marked run keeps its paragraph.
  'a marked whitespace run': { block: { type: 'paragraph', content: [leaf(' ', { marks: ['strong'] })] }, shows: ' ' },
  'a legacy text-keyed leaf': {
    block: { type: 'paragraph', content: [{ type: 'text', text: 'legacy' }] },
    shows: 'legacy',
  },
}

describe('legacy text in the mobile reader', () => {
  it('keeps marked words in a list and prefers a non-empty value, including zero', () => {
    const content = [
      { type: 'text', text: 'Open', marks: ['strong'] },
      leaf('', { text: ' issues ' }),
      leaf('today: ', { text: 'yesterday: ' }),
      { type: 'text', value: 0, text: 'one' },
    ]
    const list = { type: 'list', items: [{ content }] }
    expect(text(renderBlockNative(list, paper, 0))).toBe('•Open issues today: 0')
  })

  it('keeps the words when inline code flattens its children', () => {
    const code = { type: 'code', children: [leaf('git '), { type: 'text', text: 'status' }] }
    const block = { type: 'paragraph', content: [code] }
    expect(text(renderBlockNative(block, paper, 0))).toBe('git status')
  })
})

describe('an empty paragraph renders nothing (#36585)', () => {
  it.each(Object.entries(EMPTY))('%s → no element', (_name, block) => {
    expect(renderBlockNative(block, paper, 0)).toBeNull()
    expect(renderBlockNative(block, chat, 0)).toBeNull()
  })

  it.each(Object.entries(KEYED_BUT_EMPTY))('%s with no inline prose → no element, as on React', (_name, block) => {
    expect(renderBlockNative(block, paper, 0)).toBeNull()
  })

  it('in the leading position', () => {
    const out = rows([{ type: 'paragraph', content: [] }, para('First words')])
    expect(out[0]).toBeNull()
    expect(text(out[1])).toBe('First words')
  })

  it('between blocks', () => {
    const out = rows([para('Before'), { type: 'paragraph' }, para('After')])
    expect(out[1]).toBeNull()
    expect(out.filter((r) => r !== null).map(text)).toEqual(['Before', 'After'])
  })

  it('as the only block', () => {
    expect(rows([{ type: 'paragraph', text: '' }])).toEqual([null])
  })

  it('inside a container, the same way', () => {
    const section = renderBlockNative(
      { type: 'section', blocks: [{ type: 'paragraph', content: [] }, para('Kept')] },
      paper,
      0,
    )
    expect(text(section)).toBe('Kept')
  })
})

describe('a paragraph that holds something still renders', () => {
  it.each(Object.entries(FILLED))('%s', (_name, { block, shows }) => {
    const out = renderBlockNative(block, paper, 0)
    expect(isElement(out)).toBe(true)
    expect(text(out)).toBe(shows)
  })
})

describe('the same emptiness test as @barkpark/react (blocks/core.ts isBlankParagraphRun)', () => {
  // The marker makes React's output non-empty either way, so "renders
  // nothing" is "the output is the marker's alone".
  const marker = para('marker')
  const reactDrops = (block: Record<string, unknown>) =>
    renderPortableDocument([marker, block] as never) === renderPortableDocument([marker] as never)

  it('the oracle is live: React renders a filled paragraph and drops an empty one', () => {
    expect(reactDrops(para('x'))).toBe(false)
    expect(reactDrops({ type: 'paragraph' })).toBe(true)
  })

  const all = [
    ...Object.entries(EMPTY).map(([name, block]) => [name, block, true] as const),
    ...Object.entries(KEYED_BUT_EMPTY).map(([name, block]) => [name, block, true] as const),
    ...Object.entries(FILLED).map(([name, { block }]) => [name, block, false] as const),
  ]

  it.each(all)('%s: React and mobile agree', (_name, block, empty) => {
    expect(reactDrops(block)).toBe(empty)
    expect(renderBlockNative(block, paper, 0) === null).toBe(empty)
  })

  it('the predicate alone matches on raw runs', () => {
    expect(isBlankParagraphRun('')).toBe(true)
    expect(isBlankParagraphRun('  ')).toBe(true)
    expect(isBlankParagraphRun([])).toBe(true)
    expect(isBlankParagraphRun('x')).toBe(false)
    expect(isBlankParagraphRun(undefined)).toBe(false)
    expect(isBlankParagraphRun([{ type: 'mention', id: 'u1' }])).toBe(false)
  })
})
