// Colours and drawing helpers: the neutral skin, ink first; data and state keep colour; one rose tongue.
import { type Frame, type Rect, text, widthOf } from 'tui'
import { palette } from '@barkpark/tui-kit'
import { state } from './model.ts'

// Colours: the neutral skin, ink first; data and state keep colour; one rose tongue in the mark.

export const TONGUE = '#e5577a'
export function C() {
  const p = palette('neutral', state.scheme, 'base')
  return {
    p,
    ground: p.background,
    ink: p.foreground,
    quiet: p.mutedForeground,
    line: p.highlight,
    focusRow: p.highlight, // the focused pane's row: the quiet highlight, words bold
    pathRow: p.muted, // a row on the open path, in a pane without focus
    hover: p.mutedHover,
    chip: p.muted,
    ok: p.successText,
    warn: p.warningText,
  }
}

export type St = { fg?: string; bg?: string; bold?: boolean; underline?: boolean }
/** Rows the app's own words may use: the form's viewport while it is drawn, so a field out of view draws nothing. */
export const clip = { rows: null as { y: number; rows: number } | null }
export function w(frame: Frame, x: number, y: number, s: string, st: St = {}) {
  const c = C()
  if (clip.rows && (y < clip.rows.y || y >= clip.rows.y + clip.rows.rows)) return x + widthOf(s)
  text(frame, x, y, s, {
    fg: (st.fg ?? c.ink) as `#${string}`,
    bg: (st.bg ?? c.ground) as `#${string}`,
    bold: st.bold,
    underline: st.underline,
  })
  return x + widthOf(s)
}
export const over = (frame: Frame, r: Rect) => {
  const { x, y } = frame.pointer
  return x >= r.x && x < r.x + r.columns && y >= r.y && y < r.y + r.rows
}

/** Which pane has the keys: 0 Content, 1 the list, 2 the document. */
export function paneOf(focused: string) {
  if (focused.startsWith('content/')) return 0
  if (focused.startsWith('list/')) return 1
  return 2
}

// ------------------------------------------------------------------------------------------------
