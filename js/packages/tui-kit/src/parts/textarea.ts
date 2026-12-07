// textarea: several lines of text, a textarea inside its field (parts/textarea): label, hint and error,
// Enter for a new line, with placeholder, read-only, disabled, required and invalid. The box is knit
// (decision 0009) and as tall as its rows; text past its rows scrolls, as the browser's box does.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  truncate,
  widthOf,
} from 'tui'
import { type Common, isClick, isEnter, K, liveState, type Size, typed } from '../common.ts'
import {
  fieldDescription,
  fieldError,
  fieldLabel,
  fieldWidth,
  indexAtColumn,
  inputLook,
} from '../field.ts'
import { put } from '../paint.ts'
import { tfTallBox } from './text-field.ts'

export interface TextareaProps extends Common {
  label?: string
  description?: string
  error?: string
  placeholder?: string
  required?: boolean
  value: string
  onValueChange?: (value: string) => void
  /** Lines of text it shows (rows="3"). */
  lines?: number
  boxOnly?: boolean
  width?: number
}

export function textareaSize(props: TextareaProps): Size {
  const columns = props.width ?? (props.boxOnly ? 22 : fieldWidth())
  const box = (props.lines ?? 3) + 2
  if (props.boxOnly) return { columns, rows: box }
  return { columns, rows: (props.label ? 1 : 0) + box + (props.description || props.error ? 1 : 0) }
}

/** Where the cursor is as a line and a column. */
function lineCol(value: string, cursor: number) {
  const before = value.slice(0, cursor).split('\n')
  return { line: before.length - 1, col: before[before.length - 1].length }
}

function indexOf(value: string, line: number, col: number) {
  const lines = value.split('\n')
  const l = Math.max(0, Math.min(line, lines.length - 1))
  let at = 0
  for (let i = 0; i < l; i++) at += lines[i].length + 1
  return at + Math.min(col, lines[l].length)
}

/** One key's edit of several lines: Enter a new line, the arrows by character and line. Null when not an edit. */
export function editLines(
  value: string,
  cursor: number,
  key: Key,
): { value: string; cursor: number } | null {
  const c = Math.min(cursor, value.length)
  const insert = (s: string) => ({
    value: value.slice(0, c) + s + value.slice(c),
    cursor: c + s.length,
  })
  // A paste keeps its line breaks, Windows' \r\n and old Mac \r as \n.
  if (key.name === 'paste') return insert(key.text.replace(/\r\n?/g, '\n'))
  if (isEnter(key) || key.name === 'newline') return insert('\n')
  if (typed(key)) return insert(key.text)
  if (key.name === 'backspace')
    return c > 0
      ? { value: value.slice(0, c - 1) + value.slice(c), cursor: c - 1 }
      : { value, cursor: c }
  if (key.name === 'delete') return { value: value.slice(0, c) + value.slice(c + 1), cursor: c }
  if (key.name === 'left') return { value, cursor: Math.max(0, c - 1) }
  if (key.name === 'right') return { value, cursor: Math.min(value.length, c + 1) }
  const { line, col } = lineCol(value, c)
  if (key.name === 'up') return { value, cursor: line === 0 ? 0 : indexOf(value, line - 1, col) }
  if (key.name === 'down') {
    const last = value.split('\n').length - 1
    return { value, cursor: line === last ? value.length : indexOf(value, line + 1, col) }
  }
  if (key.name === 'home') return { value, cursor: indexOf(value, line, 0) }
  if (key.name === 'end') return { value, cursor: indexOf(value, line, Number.MAX_SAFE_INTEGER) }
  return null
}

/** Draws several lines inside a tall box from its first words row; scrolls so the cursor's line shows. */
export function drawLines(
  r: Rect,
  top: number,
  rows: number,
  value: string,
  cursor: number,
  o: { fg: string; bg: string; placeholder?: string; focused: boolean; pad?: number },
) {
  const p = K.p
  const pad = o.pad ?? 3
  const room = Math.max(1, r.columns - pad * 2)
  const x = r.x + pad
  if (!value) {
    if (o.placeholder)
      put(x, top, truncate(o.placeholder, room), { fg: p.mutedForeground, bg: o.bg })
    if (o.focused) setCursor(x, top)
    return
  }
  const lines = value.split('\n')
  const { line, col } = lineCol(value, cursor)
  const first = Math.max(0, line - rows + 1)
  for (let i = 0; i < rows && first + i < lines.length; i++)
    put(x, top + i, truncate(lines[first + i], room), { fg: o.fg, bg: o.bg })
  if (o.focused)
    setCursor(x + Math.min(widthOf(lines[line].slice(0, col)), room - 1), top + line - first)
}

function setCursor(x: number, y: number) {
  const c = K.clip
  if (x >= c.x && x < c.x + c.columns && y >= c.y && y < c.y + c.rows) K.frame.cursor = { x, y }
}

export const Textarea = definePrimitive({
  name: 'textarea',
  state: (context: PrimitiveContext<TextareaProps>) => ({ cursor: context.props().value.length }),
  api: () => ({}),
  agent: (root) => ({
    state: {
      value: root.props.value,
      invalid: !!root.props.invalid,
      readOnly: !!root.props.readOnly,
    },
    items: [],
    actions: {
      type: (args) => {
        if (root.props.readOnly || root.props.disabled) return 'read-only or disabled'
        root.props.onValueChange?.(root.props.value + (args[0] ?? ''))
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: TextareaProps
      focused: boolean
      core: { id: string }
      state: { cursor: number }
    }) => {
      const props = part.props
      const r = part.rect
      const lines = props.lines ?? 3
      let y = r.y
      if (props.label && !props.boxOnly) {
        const end = fieldLabel(r.x, y, props.label, { disabled: props.disabled })
        if (props.required) put(end, y, ' *', { fg: K.p.dangerText, bg: K.p.background })
        y++
      }
      const boxRect = { x: r.x, y, columns: r.columns, rows: lines + 2 }
      const s = liveState(props, part.focused, boxRect, `${part.core.id}/control`)
      if (part.focused) K.typing = true
      const look = inputLook({
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
        hover: s.hover,
        focus: s.focus,
      })
      const top = tfTallBox(boxRect, look)
      drawLines(boxRect, top, lines, props.value, Math.min(part.state.cursor, props.value.length), {
        fg: look.fg,
        bg: look.fill ?? K.p.background,
        placeholder: props.placeholder,
        focused: part.focused,
      })
      y += lines + 2
      if (!props.boxOnly) {
        if (props.error && props.invalid) fieldError(r.x, y, props.error, r.columns)
        else if (props.description) fieldDescription(r.x, y, props.description, r.columns)
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        const props = part.props
        const next = editLines(props.value, part.state.cursor, key)
        if (!next) return false
        if (next.value !== props.value) {
          if (props.readOnly) return true
          props.onValueChange?.(next.value)
        }
        part.state.cursor = next.cursor
        return true
      },
      // A click focuses the textarea and puts the cursor at the clicked line and cell, through the
      // same scroll drawLines draws with.
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const props = part.props
        const rows = props.lines ?? 3
        const top = part.rect.y + (props.label && !props.boxOnly ? 1 : 0) + 1
        const row = key.mouse.y - top
        if (row < 0 || row >= rows) return true
        const value = props.value
        const lines = value.split('\n')
        const { line } = lineCol(value, Math.min(part.state.cursor, value.length))
        const first = Math.max(0, line - rows + 1)
        const target = Math.min(lines.length - 1, first + row)
        part.state.cursor = indexOf(
          value,
          target,
          indexAtColumn(lines[target], key.mouse.x - (part.rect.x + 3)),
        )
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function textarea(frame: Frame, rect: Rect, props: TextareaProps) {
  Textarea.Root(frame, props, (root) =>
    props.inert || props.disabled ? Textarea.Still(root, rect) : Textarea.Control(root, rect),
  )
}
