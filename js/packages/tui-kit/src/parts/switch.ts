// switch: turns a setting on or off as soon as it changes: a track and its thumb, named by its label,
// with read-only, disabled, required and invalid (parts/switch). Space or Enter flips it. The track is
// four cells: its ends in the track's edge colour, its body in the track's ground, the thumb a dot
// that sits left when off and right when on. Not a knit box: the ring is drawn outside.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import {
  type Common,
  flash,
  isClick,
  isEnter,
  isSpace,
  K,
  liveState,
  type Size,
} from '../common.ts'
import { faded, put, ringAround } from '../paint.ts'

export interface SwitchProps extends Common {
  /** The words before the track, as a <label> holding the switch; none when a field names it. */
  label?: string
  checked: boolean
  onCheckedChange?: (next: boolean) => void
}

export const SWITCH_WIDTH = 5

/** The track and thumb, as part.css sets --bark-switch-bg, -edge and -thumb. */
export function switchGlyph(
  x: number,
  y: number,
  s: {
    checked: boolean
    hover?: boolean
    active?: boolean
    invalid?: boolean
    readOnly?: boolean
    disabled?: boolean
  },
) {
  const p = K.p
  const bg = p.background
  const live = !s.disabled && !s.readOnly
  let body = s.checked ? p.primary : p.muted
  let edge = s.checked ? p.primary : p.input
  const thumb = s.checked ? p.primaryForeground : p.mutedForeground
  if (live && s.active) body = s.checked ? p.primaryPressed : p.mutedPressed
  else if (live && s.hover) {
    body = s.checked ? p.primaryHover : p.mutedHover
    edge = s.checked ? p.primaryHover : p.input
  }
  if (s.invalid) edge = p.dangerText
  const f = (c: string) => (s.disabled ? faded(c, bg) : c)
  put(x, y, '▐', { fg: f(edge), bg })
  put(x + 1, y, s.checked ? ' ' : '●', { fg: f(thumb), bg: f(body) })
  put(x + 2, y, ' ', { bg: f(body) })
  put(x + 3, y, s.checked ? '●' : ' ', { fg: f(thumb), bg: f(body) })
  put(x + 4, y, '▌', { fg: f(edge), bg })
}

export function switchSize(props: SwitchProps): Size {
  return { columns: (props.label ? widthOf(props.label) + 1 : 0) + SWITCH_WIDTH + 2, rows: 1 }
}

export const Switch = definePrimitive({
  name: 'switch',
  state: (_context: PrimitiveContext<SwitchProps>) => ({}),
  api: (context) => ({
    toggle(key: Key | null) {
      const props = context.props()
      if (props.disabled || props.readOnly || props.inert) return false
      flash(`${context.id}/control`)
      props.onCheckedChange?.(!props.checked)
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.label ?? '',
      checked: root.props.checked,
      disabled: !!root.props.disabled,
    },
    items: [],
    actions: { toggle: () => (root.api.toggle(null) ? '' : 'disabled or read-only') },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: SwitchProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const p = K.p
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      let x = part.rect.x + 1
      if (props.label)
        x = put(x, part.rect.y, `${props.label} `, {
          fg: props.disabled ? faded(p.foreground, p.background) : p.foreground,
          bg: p.background,
        })
      switchGlyph(x, part.rect.y, {
        ...s,
        checked: props.checked,
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
      })
      // The ring goes round the track alone, as base.css rings the focused ui-switch.
      if (s.focus) ringAround({ x, y: part.rect.y, columns: SWITCH_WIDTH, rows: 1 })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => (isSpace(key) || isEnter(key) ? part.api.toggle(key) || true : false),
      mouse: (key, part) => (isClick(key) ? part.api.toggle(key) || true : false),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function switchControl(frame: Frame, rect: Rect, props: SwitchProps) {
  Switch.Root(frame, props, (root) =>
    props.inert || props.disabled ? Switch.Still(root, rect) : Switch.Control(root, rect),
  )
}
