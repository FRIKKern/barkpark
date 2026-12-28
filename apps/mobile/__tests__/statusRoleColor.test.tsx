// One status, one colour: the task board and the core-doc blocks (status-legend,
// task-detail, roadmap) paint the same status glyph, so its colour must match
// between them. The two files used to hold a colour function each, and `ready`,
// `cancelled` and `researching` came out differently.
//
// The colours are read off the RENDERED trees, not off the shared function, so a
// block that stops using it fails here too. `want` pins the values against
// paper-surface.css's `.bp-g--<role>` rules, so the blocks cannot agree on a
// wrong colour either.
import type { ReactNode } from 'react'
import { StyleSheet, Text, View, type ViewStyle } from 'react-native'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'

import { renderBlockNative } from '../src/papers/portabledoc/blocks'
import { MANIFEST_STATUS_TO_ROLE } from '../src/papers/portabledoc/blocks/status-vocab.gen'
import { ROLE_GLYPH } from '../src/papers/portabledoc/blocks/taskboard'
import { dark, light, type Theme } from '../src/ui/theme'

jest.mock('react-native-webview', () => ({ WebView: () => null }))

const GLYPHS = new Set(Object.values(ROLE_GLYPH))

/** Every stored status, aliases included, then the ways a status can be off the
 * ladder. The key is only the name shown when a case fails. */
const ROWS: Record<string, { status?: unknown }> = {
  ...Object.fromEntries(Object.keys(MANIFEST_STATUS_TO_ROLE).map((status) => [status, { status }])),
  '(unknown)': { status: 'marinating' },
  '(empty)': { status: '' },
  '(null)': { status: null },
  '(missing)': {},
}

function want(theme: Theme): Record<string, string> {
  return {
    open: theme.textMuted,
    ready: theme.text,
    in_progress: theme.accent,
    blocked: theme.warn,
    done: theme.success,
    closed: theme.success,
    cancelled: theme.textMuted,
    considering: theme.textMuted,
    researching: theme.accent,
    '(unknown)': theme.textMuted,
    '(empty)': theme.textMuted,
    '(null)': theme.textMuted,
    '(missing)': theme.textMuted,
  }
}

/** The colours of the status glyphs a block renders, in reading order. */
function glyphColors(block: unknown, theme: Theme): unknown[] {
  let tree: ReactTestRenderer | undefined
  act(() => {
    tree = create(<>{renderBlockNative(block, { theme }, 0) as ReactNode}</>)
  })
  const colors = tree!.root
    .findAllByType(Text)
    .filter((n) => typeof n.props.children === 'string' && GLYPHS.has(n.props.children))
    .map((n) => StyleSheet.flatten(n.props.style).color)
  act(() => tree!.unmount())
  return colors
}

/** Renders `block` once per row and maps each row's name to its glyph colour. */
function colorsBy(block: (row: { status?: unknown }) => unknown, theme: Theme): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(ROWS).map(([name, row]) => {
      const colors = glyphColors(block(row), theme)
      expect(`${name}: ${colors.length} glyph`).toBe(`${name}: 1 glyph`)
      return [name, colors[0]]
    }),
  )
}

/** The styles of a lane's bar and of the today line across it. */
function roadmapTrack(row: object, theme: Theme): { bar: ViewStyle; today: ViewStyle } {
  const block = { type: 'roadmap', today: 25, snapshot: [{ title: 'T', left: 0, width: 50, ...row }] }
  let tree: ReactTestRenderer | undefined
  act(() => {
    tree = create(<>{renderBlockNative(block, { theme }, 0) as ReactNode}</>)
  })
  const styles = tree!.root
    .findAllByType(View)
    .map((n) => StyleSheet.flatten(n.props.style) as ViewStyle | undefined)
    .filter((style) => style?.position === 'absolute')
  act(() => tree!.unmount())
  expect(styles).toHaveLength(2)
  return { bar: styles[0]!, today: styles[1]! }
}

/** WCAG contrast between two #rrggbb colours. */
function contrast(a: unknown, b: unknown): number {
  const luminance = (hex: unknown) => {
    const [r, g, b] = [1, 3, 5].map((i) => {
      const c = parseInt(String(hex).slice(i, i + 2), 16) / 255
      return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
    })
    return 0.2126 * r! + 0.7152 * g! + 0.0722 * b!
  }
  const [dim, lit] = [luminance(a), luminance(b)].sort((x, y) => x - y)
  return (lit! + 0.05) / (dim! + 0.05)
}

const board = (row: object) => ({ type: 'task-board', snapshot: [{ title: 'T', ...row }] })

/** The core-doc places that paint one glyph for the row's own status. */
const CORE_DOC: [string, (row: object) => unknown][] = [
  ['task-detail meta', (row) => ({ type: 'task-detail', task: { title: 'T', ...row } })],
  ['roadmap lane', (row) => ({ type: 'roadmap', snapshot: [{ title: 'T', left: 0, width: 50, ...row }] })],
]

/** The places that paint a glyph per nested row. The card's own glyph comes first
 * and is dropped below. */
const NESTED: [string, (rows: object[]) => unknown][] = [
  ['task-detail timeline', (rows) => ({ type: 'task-detail', task: { title: 'T', timeline: rows } })],
  ['task-detail children', (rows) => ({ type: 'task-detail', task: { title: 'T', children: rows } })],
]

describe.each([
  ['light', light],
  ['dark', dark],
])('status glyph colours, %s theme', (_name, theme) => {
  it('task-board follows the reference', () => {
    expect(colorsBy(board, theme)).toEqual(want(theme))
  })

  it.each(CORE_DOC)('%s matches the task-board for every status', (_place, block) => {
    expect(colorsBy(block, theme)).toEqual(colorsBy(board, theme))
  })

  it.each(NESTED)('%s matches the task-board for every status', (_place, block) => {
    const [, ...colors] = glyphColors(block(Object.values(ROWS)), theme)
    expect(Object.fromEntries(Object.keys(ROWS).map((name, i) => [name, colors[i]]))).toEqual(
      colorsBy(board, theme),
    )
    expect(colors).toHaveLength(Object.keys(ROWS).length)
  })

  it('status-legend matches the task-board, row by row', () => {
    // One status per role, in ladder order: the legend's own rows.
    const perRole = Object.keys(ROLE_GLYPH)
      .filter((role) => role !== 'unknown')
      .map((role) => Object.keys(MANIFEST_STATUS_TO_ROLE).find((s) => MANIFEST_STATUS_TO_ROLE[s] === role)!)
    const legend = glyphColors({ type: 'status-legend' }, theme)
    const boardColors = colorsBy(board, theme)
    expect(legend).toHaveLength(perRole.length)
    expect(Object.fromEntries(perRole.map((status, i) => [status, legend[i]]))).toEqual(
      Object.fromEntries(perRole.map((status) => [status, boardColors[status]])),
    )
  })

  it('roadmap bars match the task-board for every status', () => {
    const bars = Object.entries(ROWS).map(([name, row]) => [name, roadmapTrack(row, theme).bar.backgroundColor])
    expect(Object.fromEntries(bars)).toEqual(colorsBy(board, theme))
  })

  it.each(Object.entries(ROWS))('the today line stands out on a %s roadmap bar', (_status, row) => {
    const { bar, today } = roadmapTrack(row, theme)
    expect(today).toMatchObject({ left: '25%', width: 4, borderLeftWidth: 1, borderRightWidth: 1 })
    // The bar meets the edge, and the edge meets the line: 3:1 at both.
    expect(contrast(bar.backgroundColor, today.borderColor)).toBeGreaterThanOrEqual(3)
    expect(contrast(today.borderColor, today.backgroundColor)).toBeGreaterThanOrEqual(3)
  })

  it('an unmet criterion in task-detail wears the ready colour', () => {
    const task = { title: 'T', criteria: [{ text: 'a', met: false }, { text: 'b', met: true }] }
    expect(glyphColors({ type: 'task-detail', task }, theme).slice(1)).toEqual([theme.text, theme.success])
  })
})
