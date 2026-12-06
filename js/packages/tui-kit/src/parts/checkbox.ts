// checkbox: a choice a person checks or unchecks, its box and its words one control (parts/checkbox):
// unchecked, checked and mixed, read-only, disabled, and invalid in a field with its error. Space
// toggles it (a mixed box becomes checked). Not a knit box, so its ring is drawn outside, round the
// box and the words together, as the web draws it round the whole label.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import { type Common, flash, isClick, isSpace, K, liveState, type Size } from '../common.ts'
import { faded, put, ringAround } from '../paint.ts'

export type CheckState = boolean | 'mixed'
export interface CheckboxProps extends Common {
  label: string
  checked: CheckState
  onCheckedChange?: (next: CheckState) => void
}

/** The box: [ ] unchecked, a filled ▐✓▌ checked, ▐−▌ mixed, as part.css paints its ::before and ::after. */
export function checkboxGlyph(
  x: number,
  y: number,
  c: CheckState,
  s: { hover: boolean; active: boolean; invalid?: boolean; readOnly?: boolean; disabled?: boolean },
) {
  const p = K.p
  const bg = p.background
  const on = c !== false
  const mark = c === 'mixed' ? '−' : '✓'
  let edge = p.input
  let fillC: string = bg
  let markC = p.primaryForeground
  const live = !s.disabled && !s.readOnly && !s.invalid
  if (on) {
    fillC = edge = p.primary
    if (live && s.active) fillC = edge = p.primaryPressed
    else if (live && s.hover) fillC = edge = p.primaryHover
  } else if (live && s.active) {
    fillC = p.mutedPressed
    edge = p.mutedForeground
  } else if (live && s.hover) {
    edge = p.mutedForeground
  }
  if (s.invalid) {
    edge = p.dangerText
    if (on) {
      fillC = p.dangerText
      markC = p.background
    }
  }
  if (s.readOnly) {
    fillC = p.muted
    edge = p.input
    markC = p.foreground
  }
  const fade = (c2: string) => (s.disabled ? faded(c2, bg) : c2)
  if (on && !s.readOnly) {
    // Filled: the box is its fill, the mark in the mark colour.
    put(x, y, '▐', { fg: fade(fillC), bg })
    put(x + 1, y, mark, { fg: fade(markC), bg: fade(fillC), bold: true })
    put(x + 2, y, '▌', { fg: fade(fillC), bg })
    return
  }
  put(x, y, '[', { fg: fade(edge), bg })
  put(x + 1, y, on ? mark : ' ', { fg: fade(markC), bg: fade(fillC) })
  put(x + 2, y, ']', { fg: fade(edge), bg })
}

export function checkboxSize(props: CheckboxProps): Size {
  return { columns: widthOf(props.label) + 6, rows: 1 }
}

export const Checkbox = definePrimitive({
  name: 'checkbox',
  state: (_context: PrimitiveContext<CheckboxProps>) => ({}),
  api: (context) => ({
    toggle(key: Key | null) {
      const props = context.props()
      if (props.disabled || props.readOnly || props.inert) return false
      flash(`${context.id}/control`)
      props.onCheckedChange?.(props.checked === true ? false : true)
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.label,
      checked: root.props.checked === 'mixed' ? 'mixed' : root.props.checked,
      disabled: !!root.props.disabled,
    },
    items: [],
    actions: { toggle: () => (root.api.toggle(null) ? '' : 'disabled or read-only') },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: CheckboxProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const p = K.p
      const { x, y } = part.rect
      checkboxGlyph(x + 1, y, props.checked, {
        ...s,
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
      })
      put(x + 5, y, props.label, {
        fg: props.disabled ? faded(p.foreground, p.background) : p.foreground,
        bg: p.background,
      })
      if (s.focus) ringAround(part.rect)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => (isSpace(key) ? part.api.toggle(key) || true : false),
      mouse: (key, part) => (isClick(key) ? part.api.toggle(key) || true : false),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function checkbox(frame: Frame, rect: Rect, props: CheckboxProps) {
  Checkbox.Root(frame, props, (root) =>
    props.inert || props.disabled ? Checkbox.Still(root, rect) : Checkbox.Control(root, rect),
  )
}
