// The paint kit: how BarkUI's boxes, edges, rings and lists become cells. Every part draws through
// it, so a corner style, a ring or a highlight is decided here once, as base.css decides it once.
//
// A cell is 2x2 quadrants, so a corner can step in half a cell across and half a row down: the knit's
// 2px stitch becomes one quadrant. A box a person presses or types in is three rows: a half-row cap,
// its words, a half-row cap, so its corners have room to step (decision 0009). The ring on a knit box
// is drawn inside it (0006, 0009); every other part takes the same band, drawn in the cells around it.
import { type Frame, type Rect, rowText, type StyleInput, text, truncate, widthOf } from 'tui'
import { KNIT, type KnitRow } from './data/knit.ts'
import type { Corner, Hex, Palette } from './theme.ts'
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

/** A knit row ([lead, run, tail], from design/barkui-tui.json) at width `w`. */
function knitRow([lead, run, tail]: KnitRow, w: number, heavy = false) {
  // Fit both caps by trimming their outer cells, keeping the glyphs nearest the run.
  const capWidth = Math.floor(w / 2)
  const left = lead.slice(Math.max(0, lead.length - capWidth))
  const right = tail.slice(0, capWidth)
  const line = left + run.repeat(w - left.length - right.length) + right
  return heavy ? [...line].map((g) => HEAVY[g] ?? g).join('') : line
}

/**
 * The column a shape's side sits in: the first, in both kits (internal/barkui puts Side[0] there too).
 * A notch (soft, stitch) leaves its corner cell empty above it.
 */
function sideColumn(_t: KnitRow) {
  return 0
}

/** Focus draws the edge's own silhouette, solid: the same corners, with heavy lines for runs and sides. */
export const HEAVY: Record<string, string> = {
  '─': '━',
  '│': '┃',
  '┌': '┏',
  '┐': '┓',
  '└': '┗',
  '┘': '┛',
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
  // On a primary fill the ring is --bark-primary-ring, as base.css draws it on a solid button or a
  // toggle that is on: in the primary itself it would read as the fill's own edge.
  const ring = [p.primary, p.primaryHover, p.primaryPressed].includes(F as Hex)
    ? p.primaryRing
    : p.ringBorder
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
  if (w === 0) return y + 1
  const E = edged ? (look.edge as string) : F
  if (edged) {
    // A thin edge along the edged silhouette; the fill on the words' row inside it.
    const t = KNIT.edged[corner]
    put(r.x, y, knitRow(t.top, w), { fg: E, bg: ground })
    put(r.x, y + 2, knitRow(t.bottom, w), { fg: E, bg: ground })
    const sc = sideColumn(t.top)
    const cells: Cell[] = []
    for (let i = 0; i < w; i++) {
      if (i < sc || i > w - 1 - sc) cells.push([' ', ground, ground])
      else if (i === sc) cells.push([t.side[0], E, t.side[0] === '│' ? ground : F])
      else if (i === w - 1 - sc) cells.push([t.side[1], E, t.side[1] === '│' ? ground : F])
      else cells.push([' ', F, F])
    }
    // An invalid or destructive box keeps its red edge while it has focus (0009): the ring's edge stands
    // inside it, one stitch at each side of the words.
    if (look.focus && w >= 4 && isDanger(look.edge)) {
      cells[sc + 1] = ['▌', ring, F]
      cells[w - 2 - sc] = ['▐', ring, F]
    }
    setCells(r.x, y + 1, cells)
  } else if (look.fill !== null || look.focus) {
    // A box of fill: half-row caps stepped at the corners, its sides half cells.
    const t = KNIT.filled[corner]
    const F2 = look.fill ?? ground
    for (const [row, k] of [
      [0, t.top],
      [2, t.bottom],
    ] as const) {
      const line = knitRow(k, w)
      setCells(
        r.x,
        y + row,
        [...line].map((g) => (g === ' ' ? [' ', ground, ground] : [g, F2, ground]) as Cell),
      )
    }
    const cells: Cell[] = []
    for (let i = 0; i < w; i++) {
      if (i === 0) cells.push(t.side[0] === ' ' ? [' ', ground, ground] : [t.side[0], F2, ground])
      else if (i === w - 1)
        cells.push(t.side[1] === ' ' ? [' ', ground, ground] : [t.side[1], F2, ground])
      else cells.push([' ', F2, F2])
    }
    if (look.fill !== null) setCells(r.x, y + 1, cells)
  }
  if (look.focus && !(edged && isDanger(look.edge))) {
    // Focus takes the box's own silhouette (the owner's rule): the edged shape of this corner style,
    // solid, in --ui-ring-border, over the box. Over a fill, the half-row between the line and the
    // words is the ground: the 2px gap of 0006.
    const t = KNIT.edged[corner]
    put(r.x, y, knitRow(t.top, w, true), { fg: ring, bg: ground })
    put(r.x, y + 2, knitRow(t.bottom, w, true), { fg: ring, bg: ground })
    const sc = sideColumn(t.top)
    for (const [i, g] of [
      [sc, t.side[0]],
      [w - 1 - sc, t.side[1]],
    ] as const) {
      const heavy = HEAVY[g] ?? g
      put(r.x + i, y + 1, heavy, { fg: ring, bg: ground })
    }
  }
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

/** The ring around a part that is not a knit box, in the cells around `r`. */
export function ringAround(r: Rect) {
  // One focus mark on every part: the edged knit silhouette of the corner style, solid, in
  // --ui-ring-border, drawn in the cells around a part that is not a knit box. Its lead's blank cells
  // are dropped, so the ring hugs the part; the web's pale halo is left out, as on a knit box.
  const p = K.p
  const t = KNIT.edged[K.corner]
  // A lead with a glyph loses its blank cells, so the ring hugs the part; a notch keeps its empty corner.
  const hug = (k: KnitRow): KnitRow =>
    k[0].trim() === '' ? k : [k[0].trimStart(), k[1], k[2].trimEnd()]
  const w = r.columns + 2
  const s = { fg: p.ringBorder, bg: p.background }
  put(r.x - 1, r.y - 1, knitRow(hug(t.top), w, true), s)
  put(r.x - 1, r.y + r.rows, knitRow(hug(t.bottom), w, true), s)
  for (let y = r.y; y < r.y + r.rows; y++) {
    put(r.x - 1, y, HEAVY[t.side[0]] ?? t.side[0], s)
    put(r.x + r.columns, y, HEAVY[t.side[1]] ?? t.side[1], s)
  }
}

/**
 * A panel that is not a knit box (a list, a dialog, a message box): UI SDK's radius, drawn as light
 * arcs, filled. Dashed (┄ ┆) where the web draws a dashed border, so an error is told by its edge's
 * shape as well as its colour.
 */
export function panel(r: Rect, edge: string, bg: string, dashed = false) {
  if (r.columns < 2 || r.rows < 2) return
  guardWhole(r, 'panel')
  const s = { fg: edge, bg }
  const run = dashed ? '┄' : '─'
  const side = dashed ? '┆' : '│'
  put(r.x, r.y, `╭${run.repeat(r.columns - 2)}╮`, s)
  for (let y = r.y + 1; y < r.y + r.rows - 1; y++) {
    put(r.x, y, side, s)
    fill({ x: r.x + 1, y, columns: r.columns - 2, rows: 1 }, bg)
    put(r.x + r.columns - 1, y, side, s)
  }
  put(r.x, r.y + r.rows - 1, `╰${run.repeat(r.columns - 2)}╯`, s)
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
