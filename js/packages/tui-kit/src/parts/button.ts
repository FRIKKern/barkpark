// button: runs an action. Primary, secondary, quiet and destructive, in three sizes, with a pending
// state that refuses a second press (parts/button). Enter or Space presses it; pressed shows for a
// moment, as :active does under a held key.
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
import { box, type BoxLook, boxText, spinner } from '../paint.ts'

export type ButtonVariant = 'primary' | 'secondary' | 'quiet' | 'destructive'
export interface ButtonProps extends Common {
  label: string
  variant?: ButtonVariant
  size?: 'sm' | 'md' | 'lg'
  pending?: boolean
  /** A glyph before the words (the icon), or the whole face of an icon button when `label` is "". */
  icon?: string
  /** What an icon-only button is called (aria-label), for agents. */
  name?: string
  onPress?: () => void
  /** For a trigger: draws as open (data-open), as the menu, select and popover triggers do. */
  open?: boolean
}

/** The look of a button in a state, as part.css sets it: --bark-button-bg, -fg, -edge and their hover and press. */
export function buttonLook(
  variant: ButtonVariant,
  s: { hover: boolean; active: boolean; disabled?: boolean; pending?: boolean },
): BoxLook {
  const p = K.p
  if (s.disabled) {
    return variant === 'quiet'
      ? { fill: null, edge: null, fg: p.mutedForeground }
      : { fill: p.muted, edge: null, fg: p.mutedForeground }
  }
  const pressed = s.active && !s.pending
  switch (variant) {
    case 'primary':
      if (pressed)
        return { fill: p.primaryPressed, edge: p.primaryPressed, fg: p.primaryForeground }
      if (s.hover) return { fill: p.primaryHover, edge: p.primaryHover, fg: p.primaryForeground }
      return { fill: p.primary, edge: p.primary, fg: p.primaryForeground }
    case 'secondary':
      if (pressed) return { fill: p.mutedPressed, edge: p.input, fg: p.foreground }
      if (s.hover) return { fill: p.mutedHover, edge: p.input, fg: p.foreground }
      return { fill: null, edge: p.input, fg: p.foreground }
    case 'quiet':
      if (pressed) return { fill: p.mutedPressed, edge: null, fg: p.foreground }
      if (s.hover) return { fill: p.mutedHover, edge: null, fg: p.foreground }
      return { fill: null, edge: null, fg: p.foreground }
    case 'destructive':
      if (pressed) return { fill: p.dangerSoftPressed, edge: p.dangerText, fg: p.dangerText }
      if (s.hover) return { fill: p.dangerSoftHover, edge: p.dangerText, fg: p.dangerText }
      return { fill: p.dangerSoft, edge: p.dangerText, fg: p.dangerText }
  }
}

function face(props: ButtonProps, pending: boolean) {
  const icon = pending ? spinner() : props.icon
  if (!props.label) return icon ?? ''
  return icon ? `${icon} ${props.label}` : props.label
}

export function buttonSize(props: ButtonProps): Size {
  const words = widthOf(props.icon ? `x ${props.label}` : props.label) || 1
  const size = props.size ?? 'md'
  // Every size is three rows, so every button has its corners and its edge whole; the sizes differ
  // in width (padding), as a cell row cannot be 28px against 36px against 44px.
  if (!props.label) return { columns: size === 'sm' ? 4 : size === 'lg' ? 6 : 5, rows: 3 }
  return { columns: words + (size === 'sm' ? 4 : size === 'lg' ? 8 : 6), rows: 3 }
}

interface ButtonState {
  /** Pending, as UI SDK holds it while the action runs: a second press is refused. */
  pending: boolean
}

export const Button = definePrimitive({
  name: 'button',
  state: (_context: PrimitiveContext<ButtonProps>): ButtonState => ({ pending: false }),
  api: (context, state) => ({
    press(key: Key | null) {
      const props = context.props()
      if (props.disabled || props.pending || state.pending || props.inert) return false
      flash(`${context.id}/control`)
      props.onPress?.()
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.label || root.props.name || '',
      disabled: !!root.props.disabled,
      pending: !!root.props.pending,
    },
    items: [],
    actions: { press: () => (root.api.press(null) ? '' : 'disabled or pending') },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: ButtonProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const pending = !!props.pending
      const variant = props.variant ?? 'secondary'
      const look = buttonLook(variant, {
        hover: s.hover || !!props.open,
        active: s.active,
        disabled: props.disabled,
        pending,
      })
      look.focus = s.focus
      const row = box(part.rect, look)
      const bg = look.focus && look.fill === null ? K.p.background : (look.fill ?? K.p.background)
      boxText(part.rect, row, face(props, pending), look.fg, bg, {
        center: true,
        bold: variant === 'primary',
      })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) =>
        (isEnter(key) || isSpace(key)) && key.alone !== false ? part.api.press(key) || true : false,
      mouse: (key, part) => (isClick(key) ? part.api.press(key) || true : false),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/** Draws a button at `rect`: focusable when live, inert when pinned or disabled-and-inert. */
export function button(frame: Frame, rect: Rect, props: ButtonProps) {
  Button.Root(frame, props, (root) =>
    props.inert || props.disabled ? Button.Still(root, rect) : Button.Control(root, rect),
  )
}
