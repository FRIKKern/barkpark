// toggle: a button that stays on or off, such as follow or wrap lines (parts/toggle). Off, it is drawn
// as a secondary button; on, it takes the primary fill with its paired words, so its state shows at
// 3:1 or more off the ground. Enter, Space or a click turns it. Disabled is the button's muted look;
// on, it keeps a foreground edge. In a toolbar the toolbar draws its toggles (parts/toolbar.ts).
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
import { box, type BoxLook, boxText } from '../paint.ts'
import { buttonLook } from './button.ts'

export interface ToggleProps extends Common {
  label: string
  pressed: boolean
  onPressedChange?: (pressed: boolean) => void
}

/** The look of a toggle in a state, as part.css sets it: off the secondary button's, on the primary's. */
export function toggleLook(s: {
  pressed: boolean
  hover: boolean
  active: boolean
  disabled?: boolean
}): BoxLook {
  if (s.disabled) {
    const look = buttonLook('secondary', { hover: false, active: false, disabled: true })
    return s.pressed ? { ...look, edge: K.p.foreground } : look
  }
  return buttonLook(s.pressed ? 'primary' : 'secondary', s)
}

export function toggleSize(props: ToggleProps): Size {
  return { columns: (widthOf(props.label) || 1) + 6, rows: 3 }
}

export const Toggle = definePrimitive({
  name: 'toggle',
  state: (_context: PrimitiveContext<ToggleProps>) => ({}),
  api: (context) => ({
    turn(_key: Key | null) {
      const props = context.props()
      if (props.disabled || props.inert) return false
      flash(`${context.id}/control`)
      props.onPressedChange?.(!props.pressed)
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.label,
      pressed: !!root.props.pressed,
      disabled: !!root.props.disabled,
    },
    items: [],
    actions: { turn: () => (root.api.turn(null) ? '' : 'disabled') },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: ToggleProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const look = toggleLook({
        pressed: !!props.pressed,
        hover: s.hover,
        active: s.active,
        disabled: props.disabled,
      })
      look.focus = s.focus
      const row = box(part.rect, look)
      const bg = look.focus && look.fill === null ? K.p.background : (look.fill ?? K.p.background)
      boxText(part.rect, row, props.label, look.fg, bg, { center: true })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) =>
        (isEnter(key) || isSpace(key)) && key.alone !== false ? part.api.turn(key) || true : false,
      mouse: (key, part) => (isClick(key) ? part.api.turn(key) || true : false),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/** Draws a toggle at `rect`: focusable when live, inert when pinned or disabled (natively disabled, out of the Tab order). */
export function toggle(frame: Frame, rect: Rect, props: ToggleProps) {
  Toggle.Root(frame, props, (root) =>
    props.inert || props.disabled ? Toggle.Still(root, rect) : Toggle.Control(root, rect),
  )
}
