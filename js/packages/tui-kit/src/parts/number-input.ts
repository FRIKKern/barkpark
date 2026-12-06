// number-input: a number between a lowest and a highest value, inside its field (parts/number-input):
// Up and Down step it and stop at either end, Home and End go to the ends, a step button on each side
// disables at its bound, with read-only, disabled and invalid. The box and its step buttons join square:
// the knit corner is not theirs (decision 0009). The label's scrub (a drag) has no terminal counterpart.
import { definePrimitive, type Frame, type Key, type PrimitiveContext, type Rect } from 'tui'
import { type Common, isClick, K, liveState, type Size } from '../common.ts'
import {
  drawLine,
  editLine,
  fieldDescription,
  fieldError,
  fieldLabel,
  inputLook,
} from '../field.ts'
import { box, type BoxLook, boxText, put } from '../paint.ts'

export interface NumberInputProps extends Common {
  label?: string
  description?: string
  error?: string
  value: number
  min: number
  max: number
  step?: number
  onValueChange?: (value: number) => void
  /** Only the value box, as the pinned rows show it. */
  boxOnly?: boolean
  /** Only one step button, as the pinned rows show it. */
  stepOnly?: 'less' | 'more'
}

const STEP = 5
const GROUP = 22

export function numberInputSize(props: NumberInputProps): Size {
  if (props.stepOnly) return { columns: STEP, rows: 3 }
  if (props.boxOnly) return { columns: 9, rows: 3 }
  return {
    columns: Math.max(GROUP, (props.description ?? props.error ?? '').length),
    rows: (props.label ? 1 : 0) + 3 + (props.description || props.error ? 1 : 0),
  }
}

/** A step button's look: --bark-step-bg and -fg, the --ui-input edge, a hover fill; muted when disabled. */
function stepLook(s: { hover: boolean; disabled: boolean; readOnly: boolean }): BoxLook {
  const p = K.p
  if (s.disabled && !s.readOnly) return { fill: p.muted, edge: p.input, fg: p.mutedForeground }
  if (s.disabled) return { fill: null, edge: p.input, fg: p.foreground }
  return { fill: s.hover ? p.mutedHover : null, edge: p.input, fg: p.foreground }
}

function clamp(v: number, min: number, max: number) {
  return Math.max(min, Math.min(max, v))
}

export const NumberInput = definePrimitive({
  name: 'number-input',
  state: (_context: PrimitiveContext<NumberInputProps>) => ({
    cursor: 99,
    text: null as string | null,
  }),
  api: (context, state) => ({
    set(next: number) {
      const props = context.props()
      if (props.readOnly || props.disabled) return false
      const v = clamp(next, props.min, props.max)
      state.text = null
      if (v !== props.value) props.onValueChange?.(v)
      return true
    },
  }),
  agent: (root) => ({
    state: {
      value: root.props.value,
      min: root.props.min,
      max: root.props.max,
      invalid: !!root.props.invalid,
    },
    items: [],
    actions: { set: (args) => (root.api.set(Number(args[0])) ? '' : 'read-only or disabled') },
  }),
  slots: (slot, Root) => {
    type P = {
      rect: Rect
      props: NumberInputProps
      focused: boolean
      core: { id: string }
      state: { cursor: number; text: string | null }
    }
    const drawStep = (r: Rect, which: 'less' | 'more', props: NumberInputProps, hover: boolean) => {
      const atBound = which === 'less' ? props.value <= props.min : props.value >= props.max
      const look = stepLook({
        hover: hover && !props.disabled && !atBound && !props.readOnly,
        disabled: !!props.disabled || atBound || !!props.readOnly,
        readOnly: !!props.readOnly && !props.disabled,
      })
      const row = box(r, look, 'square')
      boxText(r, row, which === 'less' ? '−' : '+', look.fg, look.fill ?? K.p.background, {
        center: true,
        pad: 1,
      })
    }
    const drawValue = (part: P, r: Rect, s: { hover: boolean; focus: boolean }) => {
      const props = part.props
      const look = inputLook({
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
        hover: s.hover,
        focus: s.focus,
      })
      const row = box(r, look, 'square')
      const text = part.state.text ?? String(props.value)
      // The value stands in the middle of its box, as UI SDK centres a number input's text.
      const centre = Math.max(2, Math.floor((r.columns - text.length) / 2))
      drawLine(
        r,
        row,
        { value: text, cursor: Math.min(part.state.cursor, text.length) },
        {
          fg: look.fg,
          bg: look.fill ?? K.p.background,
          focused: part.focused,
          pad: centre,
          right: 2,
        },
      )
      return look
    }
    const draw = (part: P) => {
      const props = part.props
      const r = part.rect
      if (props.stepOnly) {
        const pins = (props.pin ?? '').split(' ')
        // A pinned step button at its bound draws disabled, under the pointer or not.
        const bound = props.disabled
          ? { ...props, value: props.stepOnly === 'less' ? props.min : props.max }
          : { ...props, value: (props.min + props.max) / 2 }
        return drawStep(r, props.stepOnly, { ...bound, disabled: false }, pins.includes('hover'))
      }
      if (props.boxOnly) {
        const s = liveState(props, part.focused, r, `${part.core.id}/control`)
        return drawValue(part, r, s)
      }
      let y = r.y
      if (props.label) fieldLabel(r.x, y++, props.label, { disabled: props.disabled })
      const g = { x: r.x, y, columns: Math.min(GROUP, r.columns), rows: 3 }
      const s = liveState(props, part.focused, g, `${part.core.id}/control`)
      if (part.focused) K.typing = true
      const less = { x: g.x, y, columns: STEP, rows: 3 }
      const more = { x: g.x + g.columns - STEP, y, columns: STEP, rows: 3 }
      const value = { x: g.x + STEP - 1, y, columns: g.columns - STEP * 2 + 2, rows: 3 }
      drawStep(less, 'less', props, false)
      drawStep(more, 'more', props, false)
      const look = drawValue(part, value, s)
      // The joins: the value box's own edge, so an invalid box stays red where it meets its buttons.
      const edge = look.focus ? K.p.ringBorder : (look.edge ?? K.p.input)
      if (!look.focus) {
        for (const x of [value.x, value.x + value.columns - 1]) {
          put(x, y, '┬', { fg: edge, bg: K.p.background })
          put(x, y + 1, '│', { fg: edge, bg: look.fill ?? K.p.background })
          put(x, y + 2, '┴', { fg: edge, bg: K.p.background })
        }
      }
      y += 3
      if (props.error && props.invalid) fieldError(r.x, y, props.error, r.columns)
      else if (props.description) fieldDescription(r.x, y, props.description, r.columns)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key: Key, part) => {
        const props = part.props
        const step = props.step ?? 1
        if (key.name === 'up') return (part.api.set(props.value + step), true)
        if (key.name === 'down') return (part.api.set(props.value - step), true)
        if (key.name === 'pageup') return (part.api.set(props.value + step * 10), true)
        if (key.name === 'pagedown') return (part.api.set(props.value - step * 10), true)
        if (key.name === 'home' && key.ctrl) return (part.api.set(props.min), true)
        if (key.name === 'end' && key.ctrl) return (part.api.set(props.max), true)
        const text = part.state.text ?? String(props.value)
        const next = editLine(
          { value: text, cursor: Math.min(part.state.cursor, text.length) },
          key,
        )
        if (!next) return false
        if (next.value !== text) {
          if (props.readOnly) return true
          if (!/^-?\d*$/.test(next.value)) return true
          part.state.text = next.value
          const n = Number(next.value)
          if (next.value !== '' && next.value !== '-' && n >= props.min && n <= props.max)
            props.onValueChange?.(n)
        }
        part.state.cursor = next.cursor
        return true
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const r = part.rect
        const y = r.y + (part.props.label ? 1 : 0)
        if (key.mouse.y < y || key.mouse.y > y + 2) return true
        if (key.mouse.x < r.x + STEP) part.api.set(part.props.value - (part.props.step ?? 1))
        else if (key.mouse.x >= r.x + Math.min(GROUP, r.columns) - STEP)
          part.api.set(part.props.value + (part.props.step ?? 1))
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function numberInput(frame: Frame, rect: Rect, props: NumberInputProps) {
  NumberInput.Root(frame, props, (root) =>
    props.inert || props.disabled ? NumberInput.Still(root, rect) : NumberInput.Control(root, rect),
  )
}
