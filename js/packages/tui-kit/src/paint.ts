// The paint kit: how BarkUI's boxes, edges, rings and lists become cells. Every part draws through
// it, so a corner style, a ring or a highlight is decided here once, as base.css decides it once.
//
// A cell is 2x2 quadrants, so a corner can step in half a cell across and half a row down: the knit's
// 2px stitch becomes one quadrant. A box a person presses or types in is three rows: a half-row cap,
// its words, a half-row cap, so its corners have room to step (decision 0009). The ring on a knit box
// is drawn inside it (0006, 0009); every other part's ring is drawn outside, edge plus pale halo.
import { type Frame, type Rect, rowText, type StyleInput, text, truncate, widthOf } from 'tui'
import type { Corner, Palette } from './theme.ts'
import { blend } from './theme.ts'

/** What every part draws with this frame: set by the app before each stage is drawn. */
export const K = {
  frame: null as unknown as Frame,
  /** Nothing is drawn outside it; a part drawn wholly outside still registers, so Tab reaches it. */
  clip: { x: 0, y: 0, columns: 0, rows: 0 } as Rect,
  p: null as unknown as Palette,
  corner: 'soft' as Corner,
  /** Live pointer hover, from the mouse; pinned states never read it. */
  pointer: { x: -1, y: -1 },
  /** Pressed flashes: a part's id, until when (ms of frame time). */
  flashes: new Map<string, number>(),
  /** Overlays (open lists, dialogs, tooltips): drawn after the page, in order, above everything. */
  layers: [] as (() => void)[],
  /** Where each focusable control was drawn, by its focus id: the app scrolls the focused one into view. */
  places: new Map<string, Rect>(),
  /** Set by a control that types text while it has the focus: the footer says digits type there. */
  typing: false,
  /** The view's width switch: a phone stage narrows boxes. */
  phone: false,
  /** The page's main column: overlays keep inside it. */
  area: { x: 0, y: 0, columns: 0, rows: 0 } as Rect,
  /** Boxes drawn partly outside the clip this frame (half a box on screen): the check fails on any. */
  partials: [] as string[],
}

/** Notes a box that would be drawn cut by the clip's edge: the showroom draws a control whole or not at all. */
function guardWhole(r: Rect, what: string) {
  const c = K.clip
  if (!c.columns || !c.rows) return
  const inside =
    r.x >= c.x && r.y >= c.y && r.x + r.columns <= c.x + c.columns && r.y + r.rows <= c.y + c.rows
  const outside =
    r.x >= c.x + c.columns || r.y >= c.y + c.rows || r.x + r.columns <= c.x || r.y + r.rows <= c.y
  if (!inside && !outside) K.partials.push(`${what} at ${r.x},${r.y} ${r.columns}x${r.rows}`)
}

export function intersect(a: Rect, b: Rect): Rect {
  const x = Math.max(a.x, b.x)
  const y = Math.max(a.y, b.y)
  const r = Math.min(a.x + a.columns, b.x + b.columns)
  const bottom = Math.min(a.y + a.rows, b.y + b.rows)
  return { x, y, columns: Math.max(0, r - x), rows: Math.max(0, bottom - y) }
}

/**
 * A cell's look as the kit's parts write it: tui's StyleInput, with its colours as the palette's
 * `#rrggbb` strings. Every palette colour is one (theme.ts), so `ink` narrows them in one place.
 */
export type Ink = Omit<StyleInput, 'fg' | 'bg'> & { fg?: string; bg?: string }

function ink(style: Ink): StyleInput {
  return style as StyleInput
}

/** One line of text, clipped to the stage. Returns the column after it. */
export function put(x: number, y: number, value: string, style: Ink) {
  return text(K.frame, x, y, value, ink(style), K.clip)
}

/** A rect of ground, clipped. */
export function fill(rect: Rect, bg: string) {
  const r = intersect(rect, K.clip)
  if (!r.columns || !r.rows) return
  const line = ' '.repeat(r.columns)
  for (let y = r.y; y < r.y + r.rows; y++) text(K.frame, r.x, y, line, ink({ bg }), K.clip)
}

/** A colour faded to half over its ground: UI SDK's disabled look (opacity 0.5). */
export function faded(fg: string, bg: string) {
  return blend(fg, bg, 0.5)
}

export function hovered(r: Rect) {
  const { x, y } = K.pointer
  return x >= r.x && x < r.x + r.columns && y >= r.y && y < r.y + r.rows
}

/** A press drawn for a moment after Enter or Space, as :active shows under a held key. */
export function flash(id: string, ms = 160) {
  K.flashes.set(id, K.frame.time + ms)
  K.frame.animate()
}

export function flashing(id: string) {
  const until = K.flashes.get(id)
  if (until === undefined) return false
  if (K.frame.time >= until) {
    K.flashes.delete(id)
    return false
  }
  K.frame.animate()
  return true
}

/** Records where a focusable control is, for scrolling it into view. */
export function place(id: string, r: Rect) {
  K.places.set(id, r)
}

// ---------------------------------------------------------------------------------------------
// The knit box.

export interface BoxLook {
  /** The box's fill; null is transparent, the ground shows. */
  fill: string | null
  /** Its 1px edge; null or the fill's own colour is no separate edge. */
  edge: string | null
  /** Words' colour. */
  fg: string
  /** Focus, drawn inside the cut: a 2px edge in --ui-ring-border, then a 2px gap in --ui-background. */
  focus?: boolean
  /** Bold words: BarkUI sets a button's label at weight 500, which a cell reads as plain. */
  bold?: boolean
  /** What the box sits on, when it is not the stage's ground (a segmented control's track). */
  ground?: string
}

type Cell = [glyph: string, fg: string, bg: string]

/** The filled silhouette of a box `w` cells wide, three rows: caps and its sides, per corner style. */
function filledRows(w: number, corner: Corner): [string, string, string][] {
  const inner = Math.max(0, w - 2)
  const run = (ch: string, n: number) => ch.repeat(Math.max(0, n))
  switch (corner) {
    case 'square':
      return [
        ['▗', run('▄', inner), '▖'],
        ['▐', '', '▌'],
        ['▝', run('▀', inner), '▘'],
      ]
    case 'stitch':
      return [
        [' ', run('▄', inner), ' '],
        ['▐', '', '▌'],
        [' ', run('▀', inner), ' '],
      ]
    case 'soft':
      return [
        [' ', `▗${run('▄', inner - 2)}▖`, ' '],
        [' ', '', ' '],
        [' ', `▝${run('▀', inner - 2)}▘`, ' '],
      ]
    case 'round':
      return [
        [' ', ` ${run('▄', inner - 2)} `, ' '],
        [' ', '', ' '],
        [' ', ` ${run('▀', inner - 2)} `, ' '],
      ]
  }
}

/**
 * The thin edge of a box with its own 1px edge: lines along it, sides in its first and last column.
 * A cell cannot step a 1px line, so the knit is marked, not drawn: stitch and round put one stitch
 * (a dot) at the corner, round one cell in for its longer arms; soft and square keep plain corners.
 * Only a filled box steps its corners (filledRows).
 */
function edgeRows(w: number, corner: Corner): string[] {
  const n = (k: number) => Math.max(0, w - k)
  switch (corner) {
    case 'square':
    case 'soft':
      return [`┌${'─'.repeat(n(2))}┐`, '││', `└${'─'.repeat(n(2))}┘`]
    case 'stitch':
      return [`·${'─'.repeat(n(2))}·`, '││', `·${'─'.repeat(n(2))}·`]
    case 'round':
      return [` ·${'─'.repeat(n(4))}· `, '││', ` ·${'─'.repeat(n(4))}· `]
  }
}

/** Where a box's words may go: from this column in, on each side. */
export function boxPad(rows: number) {
  return rows === 1 ? 1 : 2
}

function setCells(x: number, y: number, cells: Cell[]) {
  let at = x
  for (const [g, fg, bg] of cells) {
    put(at, y, g, { fg, bg })
    at++
  }
}

/**
 * Draws a knit box: three rows (half-row caps around one row of words) or one row (a small box,
 * whose corners have no row to step in, so its ends are half cells). Returns the row its words go on.
 */
export function box(r: Rect, look: BoxLook, corner: Corner = K.corner) {
  guardWhole(r, 'box')
  if (r.rows <= 3) return boxRows(r, look, corner)
  // Taller (a textarea): the top cap, sides on every middle row, the bottom cap; each row drawn
  // from the three-row box with the clip held to that row.
  const clip = K.clip
  const row = (y: number, boxY: number) => {
    K.clip = intersect(clip, { x: r.x, y, columns: r.columns, rows: 1 })
    if (K.clip.rows) boxRows({ x: r.x, y: boxY, columns: r.columns, rows: 3 }, look, corner)
  }
  row(r.y, r.y)
  for (let y = r.y + 1; y < r.y + r.rows - 1; y++) row(y, y - 1)
  row(r.y + r.rows - 1, r.y + r.rows - 3)
  K.clip = clip
  return r.y + 1
}

function boxRows(r: Rect, look: BoxLook, corner: Corner) {
  const p = K.p
  const ground = look.ground ?? p.background
  const w = r.columns
  const F = look.fill ?? ground
  const edged =
    look.edge !== null && look.edge !== look.fill && !(look.fill === null && look.edge === null)
  const ring = p.ringBorder
  const gap = look.ground ?? p.background
  if (r.rows < 3) {
    // One row: half-cell ends, no corner (a corner needs a row to step in).
    const y = r.y
    if (look.focus) {
      const cells: Cell[] = []
      for (let i = 0; i < w; i++) {
        if (i === 0) cells.push(['▐', ring, ground])
        else if (i === w - 1) cells.push(['▌', ring, ground])
        else if (i === 1) cells.push(F === gap ? [' ', F, F] : ['▐', F, gap])
        else if (i === w - 2) cells.push(F === gap ? [' ', F, F] : ['▌', F, gap])
        else cells.push([' ', F, F])
      }
      setCells(r.x, y, cells)
    } else if (edged) {
      const cells: Cell[] = []
      for (let i = 0; i < w; i++)
        cells.push(
          i === 0
            ? ['▕', look.edge as string, F]
            : i === w - 1
              ? ['▏', look.edge as string, F]
              : [' ', F, F],
        )
      setCells(r.x, y, cells)
    } else if (look.fill !== null) {
      const cells: Cell[] = []
      for (let i = 0; i < w; i++)
        cells.push(i === 0 ? ['▐', F, ground] : i === w - 1 ? ['▌', F, ground] : [' ', F, F])
      setCells(r.x, y, cells)
    }
    return y
  }
  const y = r.y + Math.floor((r.rows - 3) / 2)
  const shape = filledRows(w, corner)
  const knitSide = corner === 'soft' || corner === 'round'
  if (look.focus && !(edged && isDanger(look.edge))) {
    // The ring inside the cut: caps and sides in the ring's edge, a gap column in the ground, the fill.
    for (const row of [0, 2]) {
      const [a, mid, b] = shape[row]
      setCells(r.x, y + row, [
        [a, ring, ground],
        ...[...mid].map((g) => [g, ring, ground] as Cell),
        [b, ring, ground],
      ])
    }
    const cells: Cell[] = []
    for (let i = 0; i < w; i++) {
      if (knitSide) {
        if (i === 0 || i === w - 1) cells.push([' ', ground, ground])
        else if (i === 1) cells.push(['▌', ring, gap])
        else if (i === w - 2) cells.push(['▐', ring, gap])
        else cells.push([' ', F, F])
      } else if (i === 0) cells.push(['▐', ring, ground])
      else if (i === w - 1) cells.push(['▌', ring, ground])
      else if (i === 1) cells.push(F === gap ? [' ', F, F] : ['▐', F, gap])
      else if (i === w - 2) cells.push(F === gap ? [' ', F, F] : ['▌', F, gap])
      else cells.push([' ', F, F])
    }
    setCells(r.x, y + 1, cells)
    return y + 1
  }
  if (edged) {
    // The 1px edge as thin lines along the silhouette; the fill on the words' row inside it.
    const E = look.edge as string
    const rows = edgeRows(w, corner)
    put(r.x, y, rows[0], { fg: E, bg: ground })
    put(r.x, y + 2, rows[2], { fg: E, bg: ground })
    const cells: Cell[] = []
    for (let i = 0; i < w; i++) {
      if (i === 0) cells.push([rows[1][0], E, ground])
      else if (i === w - 1) cells.push([rows[1][1], E, ground])
      else cells.push([' ', F, F])
    }
    // Focus on a box whose own edge must keep its colour (an invalid box stays red): the ring's
    // edge stands inside it, as two side stitches, since the caps hold the red edge.
    if (look.focus) {
      const a = 1
      const b = w - 2
      cells[a] = ['▌', ring, F]
      cells[b] = ['▐', ring, F]
    }
    setCells(r.x, y + 1, cells)
    return y + 1
  }
  if (look.fill === null) return y + 1
  for (const row of [0, 2]) {
    const [a, mid, b] = shape[row]
    setCells(r.x, y + row, [
      [a, F, ground],
      ...[...mid].map((g) => [g, F, ground] as Cell),
      [b, F, ground],
    ])
  }
  const [a, , b] = shape[1]
  const cells: Cell[] = []
  for (let i = 0; i < w; i++) {
    if (i === 0) cells.push(a === ' ' ? [' ', ground, ground] : [a, F, ground])
    else if (i === w - 1) cells.push(b === ' ' ? [' ', ground, ground] : [b, F, ground])
    else cells.push([' ', F, F])
  }
  setCells(r.x, y + 1, cells)
  return y + 1
}

function isDanger(c: string | null) {
  return c !== null && (c === K.p.dangerText || c === K.p.danger || c === K.p.destructive)
}

/** Words inside a box, from its left pad, cut to fit. */
export function boxText(
  r: Rect,
  row: number,
  words: string,
  fg: string,
  bg: string | null,
  opts: { bold?: boolean; center?: boolean; pad?: number } = {},
) {
  const pad = opts.pad ?? boxPad(r.rows)
  const room = Math.max(0, r.columns - pad * 2)
  const shown = truncate(words, room)
  const x = opts.center ? r.x + Math.floor((r.columns - widthOf(shown)) / 2) : r.x + pad
  return put(x, row, shown, { fg, bg: bg ?? K.p.background, bold: opts.bold })
}

// ---------------------------------------------------------------------------------------------
// Rings and panels.

/**
 * The ring outside a part that is not a knit box: the 2px edge in --ui-ring-border hugging it and the
 * pale --ui-ring halo beyond, drawn in the cells around `r`. Its corners meet at a point, so they close.
 */
export function ringAround(r: Rect) {
  // One focus mark on every part: the knit box's ring (a half-cell band in --ui-ring-border, its
  // corners a quadrant), drawn here in the cells around a part that is not a knit box. The web's
  // pale halo would fill whole cells and is left out, as it is inside a knit box.
  const p = K.p
  const s = { fg: p.ringBorder, bg: p.background }
  const right = r.x + r.columns
  const bottom = r.y + r.rows
  put(r.x - 1, r.y - 1, '▗', s)
  put(right, r.y - 1, '▖', s)
  put(r.x - 1, bottom, '▝', s)
  put(right, bottom, '▘', s)
  for (let x = r.x; x < right; x++) {
    put(x, r.y - 1, '▄', s)
    put(x, bottom, '▀', s)
  }
  for (let y = r.y; y < bottom; y++) {
    put(r.x - 1, y, '▐', s)
    put(right, y, '▌', s)
  }
}

/** A panel that is not a knit box (a list, a dialog): UI SDK's radius, drawn as light arcs, filled. */
export function panel(r: Rect, edge: string, bg: string) {
  if (r.columns < 2 || r.rows < 2) return
  guardWhole(r, 'panel')
  const s = { fg: edge, bg }
  put(r.x, r.y, `╭${'─'.repeat(r.columns - 2)}╮`, s)
  for (let y = r.y + 1; y < r.y + r.rows - 1; y++) {
    put(r.x, y, '│', s)
    fill({ x: r.x + 1, y, columns: r.columns - 2, rows: 1 }, bg)
    put(r.x + r.columns - 1, y, '│', s)
  }
  put(r.x, r.y + r.rows - 1, `╰${'─'.repeat(r.columns - 2)}╯`, s)
}

/** A shadow under an overlay: one cell of the ground darkened, right and below, as --ui-shadow lifts it. */
export function shadow(r: Rect) {
  const p = K.p
  const dark = blend('#000000', p.background, p.scheme === 'light' ? 0.08 : 0.5)
  const cells = K.frame.cells
  const blank = (x: number, y: number) =>
    y >= 0 && y < cells.rows && x >= 0 && x < cells.columns && rowText(cells, y)[x] === ' '
  const tint = (x: number, y: number) => {
    // Only where the cell holds nothing: a shadow never wipes words or a box under it.
    if (blank(x, y)) put(x, y, ' ', { bg: dark })
  }
  for (let x = r.x + 1; x <= r.x + r.columns; x++) tint(x, r.y + r.rows)
  for (let y = r.y + 1; y < r.y + r.rows; y++) tint(r.x + r.columns, y)
}

/** One row of a list: words, a quiet --bark-highlight fill when highlighted (no edge bar, ever). */
export function listRow(
  r: Rect,
  words: string,
  o: {
    highlighted?: boolean
    disabled?: boolean
    selected?: boolean
    bg: string
    pending?: boolean
  },
) {
  const p = K.p
  const bg = o.highlighted && !o.disabled ? p.highlight : o.bg
  const fg = o.disabled ? faded(p.foreground, o.bg) : p.foreground
  fill(r, bg)
  // A disabled row the keys stopped on takes no fill (UI SDK's): its words are underlined instead, so
  // where the keys are still shows, with no edge bar at the row's side.
  put(r.x + 1, r.y, truncate(words, Math.max(0, r.columns - 4)), {
    fg,
    bg,
    underline: o.highlighted && o.disabled,
  })
  if (o.selected) put(r.x + r.columns - 2, r.y, '•', { fg, bg })
  if (o.pending) put(r.x + r.columns - 2, r.y, spinner(), { fg: p.mutedForeground, bg })
}

const SPIN = ['◐', '◓', '◑', '◒']
/** UI SDK's spinner, a quarter turn every 120 ms. */
export function spinner() {
  K.frame.animate()
  return SPIN[Math.floor(K.frame.time / 120) % 4]
}

export { truncate, widthOf }
