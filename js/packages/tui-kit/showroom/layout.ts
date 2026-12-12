// A stage's rows, laid out the way showroom.css lays out [data-demo-row]: a quiet label on its own
// line, then the row's items left to right with a gap, wrapping to the stage's width.
import type { Frame, Rect } from 'tui'
import type { Size } from '../src/common.ts'
import { K } from '../src/paint.ts'

/** The stage's width (a phone stage is 48 columns at most), set before a page is built. */
export function stageWidth() {
  return K.phone ? Math.min(K.area.columns, 48) : K.area.columns
}

/** The columns a page's rows lay out in: the stage less its edge and padding, for a part as wide as its row. */
export function rowWidth() {
  return stageWidth() - 6
}

export interface Item {
  size: Size
  draw: (frame: Frame, rect: Rect) => void
  /** Cells kept clear around it: a ring drawn outside needs one. */
  margin?: number
}

export interface DemoRow {
  label?: string
  items: Item[]
  /** Columns between items; 2 unless set. */
  gap?: number
}

export interface Placed {
  item: Item
  rect: Rect
}

export interface LaidRow {
  label?: string
  labelY: number
  placed: Placed[]
  height: number
}

/** Lays rows out from (x, y) in `columns`, returns each row's items placed and the height used. */
export function layRows(rows: DemoRow[], x: number, y: number, columns: number, roomy = false) {
  const out: LaidRow[] = []
  let at = y
  for (const row of rows) {
    const start = at
    const labelY = at
    // On a tall screen a blank row follows the label, as the web's 10px gap does; on a short one it is saved.
    if (row.label) at += roomy ? 2 : 1
    const gap = row.gap ?? 2
    let cx = x
    let lineTop = at
    let lineHeight = 0
    const placed: Placed[] = []
    for (const item of row.items) {
      const m = item.margin ?? 0
      const w = Math.min(item.size.columns, columns - m * 2)
      const h = item.size.rows
      if (cx > x && cx + w + m * 2 > x + columns) {
        centre(placed, lineTop, lineHeight)
        lineTop += lineHeight + 1
        cx = x
        lineHeight = 0
      }
      placed.push({ item, rect: { x: cx + m, y: lineTop + m, columns: w, rows: h } })
      cx += w + m * 2 + gap
      lineHeight = Math.max(lineHeight, h + m * 2)
    }
    at = lineTop + lineHeight
    centre(placed, lineTop, lineHeight)
    out.push({ label: row.label, labelY, placed, height: at - start })
    at += 1
  }
  return { rows: out, height: Math.max(0, at - y - 1) }
}

/** Items on one line share its middle, as align-items: center does. */
function centre(placed: Placed[], top: number, height: number) {
  for (const p of placed) {
    if (p.rect.y < top) continue
    const m = p.item.margin ?? 0
    const free = height - p.rect.rows - m * 2
    if (free > 0 && p.rect.y === top + m) p.rect.y += Math.floor(free / 2)
  }
}
