// text-field: one line of text, an input inside its field (parts/text-field): label, hint and error,
// with placeholder, read-only, disabled, required and invalid. It edits the way a shell does.
// This file also holds what the other text boxes share (the tf* helpers): a knit box of many rows, and
// the list that opens over the page from a box (autocomplete, combobox, trigger-menu).
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  truncate,
  widthOf,
} from 'tui'
import { type Common, isClick, K, liveState, type Size } from '../common.ts'
import {
  drawLine,
  editLine,
  fieldDescription,
  fieldError,
  fieldLabel,
  fieldWidth,
  indexAtColumn,
  inputLook,
  type Line,
} from '../field.ts'
import { box, type BoxLook, fill, intersect, listRow, panel, put, shadow } from '../paint.ts'

// ------------------------------------------------------------------------------------------------
// Shared by the text boxes.

/** Whether the part is drawn on screen now (a control scrolled out still registers, but draws nothing). */
export function tfOnScreen() {
  return K.clip.columns > 0 && K.clip.rows > 0
}

/** A knit box of any height (a textarea): paint.ts's box() draws the caps and every words row. */
export function tfTallBox(r: Rect, look: BoxLook) {
  return box(r, look)
}

export type TfEntry =
  | { kind: 'item'; label: string; highlighted?: boolean; disabled?: boolean; selected?: boolean }
  | { kind: 'label'; text: string }
  | { kind: 'separator' }
  | { kind: 'empty'; text: string }

export function tfListSize(entries: TfEntry[], min = 18): Size {
  const w = Math.max(
    min,
    ...entries.map((e) =>
      e.kind === 'item' ? e.label.length + 6 : e.kind === 'separator' ? 0 : e.text.length + 4,
    ),
  )
  return { columns: w, rows: entries.length + 2 }
}

/**
 * The list a box opens over the page: UI SDK's popover with the --ui-input edge (so it stands at 3:1
 * off the page), each highlighted row a quiet --bark-highlight fill, group labels in --ui-foreground,
 * separators in --ui-border, and its empty line. A disabled row that the keys reach takes no fill; its
 * words are underlined instead (listRow in paint.ts), with no edge bar at the row's ends.
 */
export function tfList(r: Rect, entries: TfEntry[], o: { lift?: boolean } = {}) {
  const p = K.p
  const bg = p.background
  if (o.lift) shadow(r)
  panel(r, p.input, bg)
  const inner = { x: r.x + 1, columns: r.columns - 2 }
  entries.forEach((e, i) => {
    const y = r.y + 1 + i
    if (y >= r.y + r.rows - 1) return
    const row = { x: inner.x, y, columns: inner.columns, rows: 1 }
    if (e.kind === 'item') {
      listRow(row, e.label, {
        bg,
        highlighted: e.highlighted,
        disabled: e.disabled,
        selected: e.selected,
      })
    } else if (e.kind === 'label') {
      fill(row, bg)
      put(row.x + 1, y, truncate(e.text, row.columns - 2), { fg: p.foreground, bg, bold: true })
    } else if (e.kind === 'separator') {
      put(row.x, y, '─'.repeat(row.columns), { fg: p.border, bg })
    } else {
      fill(row, bg)
      put(row.x + 1, y, truncate(e.text, row.columns - 2), { fg: p.foreground, bg })
    }
  })
}

/** Where a list opens: under `anchor` from column `x`, or above it when the screen has no room below. */
export function tfPlace(anchor: Rect, size: Size, x = anchor.x): Rect {
  const screen = K.frame.rect
  const below = anchor.y + anchor.rows
  const fits = below + size.rows <= screen.rows - 1
  const y = fits ? below : Math.max(0, anchor.y - size.rows)
  const left = Math.max(0, Math.min(x, screen.columns - size.columns - 1))
  return { x: left, y, columns: size.columns, rows: size.rows }
}

/** An item's words, matched as UI SDK's default filter does: the typed text anywhere in it, any case. */
export function tfMatches(label: string, query: string) {
  return label.toLowerCase().includes(query.toLowerCase())
}

/** Moves a highlight through `n` rows, from `at` (-1 for none), wrapping as UI SDK's lists loop. */
export function tfStep(at: number, n: number, key: Key): number | null {
  if (!n) return null
  if (key.name === 'down') return at < 0 ? 0 : (at + 1) % n
  if (key.name === 'up') return at < 0 ? n - 1 : (at - 1 + n) % n
  if (key.name === 'home' && key.ctrl) return 0
  if (key.name === 'end' && key.ctrl) return n - 1
  return null
}

// ------------------------------------------------------------------------------------------------
// text-field

export interface TextFieldProps extends Common {
  label?: string
  description?: string
  error?: string
  placeholder?: string
  required?: boolean
  value: string
  onValueChange?: (value: string) => void
  /** Only the input, as the pinned rows show it. */
  boxOnly?: boolean
  width?: number
}

export function textFieldSize(props: TextFieldProps): Size {
  const columns = props.width ?? (props.boxOnly ? 16 : fieldWidth())
  if (props.boxOnly) return { columns, rows: 3 }
  return { columns, rows: (props.label ? 1 : 0) + 3 + (props.description || props.error ? 1 : 0) }
}

interface TextState {
  cursor: number
  /** The first column the line was last drawn from: a click is placed through it. */
  start: number
}

/** Edits a controlled line by one key; read-only takes the cursor keys but no edit. True when it took the key. */
export function tfEdit(
  props: { value: string; readOnly?: boolean; onValueChange?: (v: string) => void },
  state: { cursor: number },
  key: Key,
) {
  const line: Line = { value: props.value, cursor: Math.min(state.cursor, props.value.length) }
  const next = editLine(line, key)
  if (!next) return false
  if (next.value !== props.value) {
    if (props.readOnly) return true
    props.onValueChange?.(next.value)
  }
  state.cursor = next.cursor
  K.frame.redraw()
  return true
}

export const TextField = definePrimitive({
  name: 'text-field',
  state: (context: PrimitiveContext<TextFieldProps>): TextState => ({
    cursor: context.props().value.length,
    start: 0,
  }),
  api: () => ({}),
  agent: (root) => ({
    state: {
      value: root.props.value,
      invalid: !!root.props.invalid,
      readOnly: !!root.props.readOnly,
      disabled: !!root.props.disabled,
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
      props: TextFieldProps
      focused: boolean
      core: { id: string }
      state: TextState
    }) => {
      const props = part.props
      const r = part.rect
      let y = r.y
      if (props.label && !props.boxOnly) {
        const end = fieldLabel(r.x, y, props.label, { disabled: props.disabled })
        if (props.required) put(end, y, ' *', { fg: K.p.dangerText, bg: K.p.background })
        y++
      }
      const boxRect = { x: r.x, y, columns: r.columns, rows: 3 }
      const s = liveState(props, part.focused, boxRect, `${part.core.id}/control`)
      if (part.focused) K.typing = true
      const look = inputLook({
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
        hover: s.hover,
        focus: s.focus,
      })
      const row = box(boxRect, look)
      const bg = look.fill ?? K.p.background
      drawLine(
        boxRect,
        row,
        {
          value: props.value,
          cursor: part.focused ? Math.min(part.state.cursor, props.value.length) : 0,
        },
        {
          placeholder: props.placeholder,
          fg: look.fg,
          bg,
          focused: part.focused,
          pad: 3,
          drawn: (start) => (part.state.start = start),
        },
      )
      y += 3
      if (!props.boxOnly) {
        if (props.error && props.invalid) fieldError(r.x, y, props.error, r.columns)
        else if (props.description) fieldDescription(r.x, y, props.description, r.columns)
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => tfEdit(part.props, part.state, key),
      // A click focuses the field (tui gives the focus first) and, on the words row, puts the cursor
      // at the clicked cell, as a browser does; the same scroll the line is drawn with is undone.
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const props = part.props
        const top = part.rect.y + (props.label && !props.boxOnly ? 1 : 0)
        if (key.mouse.y !== top + 1) return true
        // The line on screen was drawn from part.state.start (0 while unfocused). tui hands the focus
        // over before this runs, so part.focused cannot say how it was drawn.
        const pad = 3
        part.state.cursor = indexAtColumn(
          props.value,
          part.state.start + Math.max(0, key.mouse.x - (part.rect.x + pad)),
        )
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function textField(frame: Frame, rect: Rect, props: TextFieldProps) {
  TextField.Root(frame, props, (root) =>
    props.inert || props.disabled ? TextField.Still(root, rect) : TextField.Control(root, rect),
  )
}

/** An open list: lifted by its shadow when it hangs below its box; above it, the shadow would fall on the box. */
export function tfListAt(r: Rect, entries: TfEntry[], anchor: Rect) {
  tfList(r, entries, { lift: r.y >= anchor.y + anchor.rows })
}
