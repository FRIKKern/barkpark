// What every text box shares (parts/text-field part.css): the field's label, description and error,
// the input's look in each state, and one line of text edited the way a shell edits it (tui's
// createTextEditing), drawn inside a knit box with the terminal's own cursor.
import { createTextEditing, type Key, type Rect, truncate, widthOf } from 'tui'
import { type BoxLook, faded, K, put } from './paint.ts'

/** The field's width, --bark-field-width (16rem), in cells; narrower on a phone stage. */
export function fieldWidth() {
  return K.phone ? 26 : 32
}

export interface InputState {
  invalid?: boolean
  readOnly?: boolean
  disabled?: boolean
  hover?: boolean
  focus?: boolean
}

/** --bark-input-bg, -fg and -edge in a state: invalid is a danger edge that stays under the pointer and with focus. */
export function inputLook(s: InputState): BoxLook {
  const p = K.p
  if (s.disabled) return { fill: p.muted, edge: p.input, fg: p.mutedForeground }
  const edge = s.invalid ? p.dangerText : s.hover && !s.readOnly ? p.mutedForeground : p.input
  return { fill: s.readOnly ? p.muted : null, edge, fg: p.foreground, focus: s.focus }
}

export function fieldLabel(x: number, y: number, words: string, o: { disabled?: boolean } = {}) {
  const p = K.p
  return put(x, y, words, {
    fg: o.disabled ? faded(p.foreground, p.background) : p.foreground,
    bg: p.background,
    bold: true,
  })
}

export function fieldDescription(x: number, y: number, words: string, width: number) {
  const p = K.p
  return put(x, y, truncate(words, width), { fg: p.mutedForeground, bg: p.background })
}

export function fieldError(x: number, y: number, words: string, width: number) {
  const p = K.p
  return put(x, y, truncate(words, width), { fg: p.dangerText, bg: p.background })
}

const editing = createTextEditing()

/** The index in `text` at display column `column` (clamped to the text): where a click puts the cursor. */
export function indexAtColumn(text: string, column: number) {
  let at = 0
  let index = 0
  for (const ch of text) {
    const w = widthOf(ch)
    if (at + w > column) return index
    at += w
    index += ch.length
  }
  return text.length
}

export interface Line {
  value: string
  cursor: number
}

/** One key's edit of a line: the new line, or null when the key is not an edit. */
export function editLine(line: Line, key: Key): Line | null {
  if (key.name === 'paste') {
    // A paste lands whole on one line, its line breaks and runs of space as one space; the cursor
    // goes after what was inserted, not after what was pasted.
    const inserted = key.text.replace(/\s+/g, ' ')
    const value = line.value.slice(0, line.cursor) + inserted + line.value.slice(line.cursor)
    return { value, cursor: line.cursor + inserted.length }
  }
  const next = editing.edit(line, key)
  return next ? { value: next.value, cursor: next.cursor } : null
}

/**
 * Draws a line of text inside a box's words row: the placeholder when empty, the value scrolled so the
 * cursor shows, and the terminal's cursor at it while focused. `mask` draws each character as a dot.
 */
export function drawLine(
  r: Rect,
  row: number,
  line: Line,
  o: {
    placeholder?: string
    fg: string
    bg: string
    focused: boolean
    mask?: boolean
    pad?: number
    right?: number
    /** Told the first column the line is drawn from, so a click can be placed through it. */
    drawn?: (start: number) => void
  },
) {
  const p = K.p
  const pad = o.pad ?? 2
  const room = Math.max(1, r.columns - pad - (o.right ?? pad))
  const x = r.x + pad
  if (!line.value) {
    if (o.placeholder)
      put(x, row, truncate(o.placeholder, room), { fg: p.mutedForeground, bg: o.bg })
    if (o.focused) setCursor(x, row)
    o.drawn?.(0)
    return
  }
  const shown = o.mask ? '•'.repeat([...line.value].length) : line.value
  const before = o.mask
    ? [...line.value.slice(0, line.cursor)].length
    : widthOf(line.value.slice(0, line.cursor))
  // Unfocused, a line shows from its start; focused, it scrolls so the cursor shows.
  const start = o.focused ? Math.max(0, before - room + 1) : 0
  o.drawn?.(start)
  const visible = [...shown].slice(start).join('')
  put(x, row, truncate(visible, room, ''), { fg: o.fg, bg: o.bg })
  if (o.focused) setCursor(x + before - start, row)
}

function setCursor(x: number, y: number) {
  const c = K.clip
  if (x >= c.x && x < c.x + c.columns && y >= c.y && y < c.y + c.rows) K.frame.cursor = { x, y }
}
