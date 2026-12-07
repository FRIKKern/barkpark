// radio: picks one option of a few, named by its field, the ring and its words one control
// (parts/radio). One Tab stop for the group; the arrow keys move the choice and pass a disabled
// option; read-only keeps its choice; a disabled group is passed over. Not a knit box: its focus ring
// is drawn outside, round the focused option's ring and words.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import { type Common, flash, isClick, isSpace, K, liveState, type Size } from '../common.ts'
import { fieldDescription, fieldError, fieldLabel } from '../field.ts'
import { faded, put, ringAround } from '../paint.ts'

export interface RadioOption {
  value: string
  label: string
  disabled?: boolean
}

export interface RadioGroupProps extends Common {
  label?: string
  description?: string
  error?: string
  options: RadioOption[]
  value: string
  onValueChange?: (value: string) => void
}

export interface RadioLook {
  checked: boolean
  hover?: boolean
  active?: boolean
  invalid?: boolean
  readOnly?: boolean
  disabled?: boolean
}

/** The ring and its dot, as part.css paints ::before: ○ unchecked, ◉ checked in --ui-primary. */
export function radioGlyph(x: number, y: number, s: RadioLook) {
  const p = K.p
  const bg = p.background
  const live = !s.disabled && !s.readOnly
  let edge = p.input
  let gap = bg
  let glyph = s.checked ? '◉' : '○'
  if (s.checked) {
    edge = live && s.active ? p.primaryPressed : live && s.hover ? p.primaryHover : p.primary
  } else if (live && (s.hover || s.active)) {
    edge = p.mutedForeground
    if (s.active) gap = p.mutedPressed
  }
  if (s.invalid) edge = p.dangerText
  if (s.readOnly) {
    gap = p.muted
    edge = s.checked ? p.foreground : p.input
  }
  if (s.disabled) edge = faded(edge, bg)
  if (!s.checked && live && s.active) glyph = '●'
  put(x, y, glyph, { fg: !s.checked && live && s.active ? p.mutedPressed : edge, bg: gap })
}

const ROW = 2 // an option every second row: the focus ring needs the rows above and below it

export function radioGroupSize(props: RadioGroupProps): Size {
  const words = Math.max(
    ...props.options.map((o) => widthOf(o.label) + 4),
    widthOf(props.label ?? ''),
    widthOf(props.description ?? ''),
    widthOf(props.error ?? ''),
  )
  const head = (props.label ? 1 : 0) + (props.description ? 1 : 0)
  return {
    columns: words + 1,
    rows: head + (head ? 1 : 0) + props.options.length * ROW - 1 + (props.error ? 2 : 0),
  }
}

export const RadioGroup = definePrimitive({
  name: 'radio-group',
  state: (_context: PrimitiveContext<RadioGroupProps>) => ({ at: '' }),
  api: (context, state) => {
    const enabled = () => context.props().options.filter((o) => !o.disabled)
    return {
      /** The option the keys are on: the checked one, else the first enabled one. */
      current() {
        const props = context.props()
        const at = state.at || props.value
        return enabled().some((o) => o.value === at) ? at : (enabled()[0]?.value ?? '')
      },
      move(by: number, key: Key | null) {
        const props = context.props()
        const list = enabled()
        if (!list.length) return false
        const i = list.findIndex((o) => o.value === this.current())
        const next =
          by === Number.POSITIVE_INFINITY
            ? list.length - 1
            : by === Number.NEGATIVE_INFINITY
              ? 0
              : (i + by + list.length) % list.length
        state.at = list[next].value
        if (!props.readOnly) {
          props.onValueChange?.(state.at)
          flash(`${context.id}/control`)
        }
        return true
      },
      check(key: Key | null) {
        const props = context.props()
        if (props.readOnly || props.disabled) return false
        props.onValueChange?.(this.current())
        flash(`${context.id}/control`)
        return true
      },
    }
  },
  agent: (root) => ({
    state: { value: root.props.value, label: root.props.label ?? '' },
    items: root.props.options.map((o) => ({ value: o.value, label: o.label })),
    actions: {
      check: (args) => {
        const o = root.props.options.find((x) => x.value === args[0])
        if (!o || o.disabled || root.props.readOnly) return `cannot check "${args[0]}"`
        root.props.onValueChange?.(o.value)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: RadioGroupProps
      focused: boolean
      core: { id: string }
      api: { current: () => string }
    }) => {
      const props = part.props
      const p = K.p
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      let { x, y } = part.rect
      if (props.label) fieldLabel(x, y++, props.label, { disabled: props.disabled })
      if (props.description) fieldDescription(x, y++, props.description, part.rect.columns)
      if (props.label || props.description) y++
      const at = part.api.current()
      props.options.forEach((o, i) => {
        const oy = y + i * ROW
        const disabled = props.disabled || o.disabled
        const here = o.value === at
        radioGlyph(x + 1, oy, {
          checked: o.value === props.value,
          hover: here && s.hover,
          active: here && s.active,
          invalid: props.invalid,
          readOnly: props.readOnly,
          disabled,
        })
        put(x + 3, oy, o.label, {
          fg: disabled ? faded(p.foreground, p.background) : p.foreground,
          bg: p.background,
        })
        if (here && s.focus) ringAround({ x, y: oy, columns: widthOf(o.label) + 4, rows: 1 })
      })
      if (props.error) fieldError(x, y + props.options.length * ROW, props.error, part.rect.columns)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        if (key.name === 'down' || key.name === 'right') return part.api.move(1, key)
        if (key.name === 'up' || key.name === 'left') return part.api.move(-1, key)
        if (key.name === 'home') return part.api.move(Number.NEGATIVE_INFINITY, key)
        if (key.name === 'end') return part.api.move(Number.POSITIVE_INFINITY, key)
        if (isSpace(key)) return part.api.check(key) || true
        return false
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const props = part.props
        const head = (props.label ? 1 : 0) + (props.description ? 1 : 0)
        const top = part.rect.y + head + (head ? 1 : 0)
        const i = (key.mouse.y - top) / ROW
        const o = props.options[i]
        if (Number.isInteger(i) && o && !o.disabled && !props.readOnly) {
          props.onValueChange?.(o.value)
          part.state.at = o.value
        }
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function radioGroup(frame: Frame, rect: Rect, props: RadioGroupProps) {
  RadioGroup.Root(frame, props, (root) =>
    props.inert || props.disabled ? RadioGroup.Still(root, rect) : RadioGroup.Control(root, rect),
  )
}

/** One radio on its own, pinned in a state, as the example's inert rows show it. */
export interface RadioProps extends Common {
  label: string
  checked: boolean
}

export function radioSize(props: RadioProps): Size {
  return { columns: widthOf(props.label) + 4, rows: 1 }
}

export function radio(_frame: Frame, rect: Rect, props: RadioProps) {
  const p = K.p
  const pins = (props.pin ?? '').split(/\s+/)
  radioGlyph(rect.x + 1, rect.y, {
    checked: props.checked,
    hover: pins.includes('hover'),
    active: pins.includes('active'),
    invalid: props.invalid,
    readOnly: props.readOnly,
    disabled: props.disabled,
  })
  put(rect.x + 3, rect.y, props.label, { fg: p.foreground, bg: p.background })
  if (pins.includes('focus-visible')) ringAround(rect)
}
