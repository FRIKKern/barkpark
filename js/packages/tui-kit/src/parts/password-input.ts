// password-input: a password, hidden as it is typed, with a button beside it that shows and hides it
// (parts/password-input): label, hint and error, with read-only, disabled and invalid, each hidden and
// shown. Both the box and the show button are knit (decision 0009). A hidden password draws each
// character as a dot in the field's text colour; the button's eye is drawn as ◉, slashed as ⊘ once shown.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect } from 'tui'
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
import {
  drawLine,
  fieldDescription,
  fieldError,
  fieldLabel,
  fieldWidth,
  inputLook,
} from '../field.ts'
import { box, type BoxLook, boxText } from '../paint.ts'
import { tfEdit } from './text-field.ts'

export interface PasswordInputProps extends Common {
  label?: string
  description?: string
  error?: string
  value: string
  visible: boolean
  onValueChange?: (value: string) => void
  onVisibleChange?: (visible: boolean) => void
  /** Only the box, as the pinned rows show it. */
  boxOnly?: boolean
  /** Only the show button, as the pinned rows show it. */
  toggleOnly?: boolean
  width?: number
}

const TOGGLE = 5

export function passwordInputSize(props: PasswordInputProps): Size {
  if (props.toggleOnly) return { columns: TOGGLE, rows: 3 }
  if (props.boxOnly) return { columns: props.width ?? 20, rows: 3 }
  const columns = props.width ?? fieldWidth()
  return { columns, rows: (props.label ? 1 : 0) + 3 + (props.description || props.error ? 1 : 0) }
}

/** The show button's look: --bark-password-toggle-bg and -fg, its --ui-input edge, hover and press fills. */
function toggleLook(s: {
  hover: boolean
  active: boolean
  disabled?: boolean
  focus: boolean
}): BoxLook {
  const p = K.p
  if (s.disabled) return { fill: p.muted, edge: null, fg: p.mutedForeground }
  const fill = s.active ? p.mutedPressed : s.hover ? p.mutedHover : null
  return { fill, edge: p.input, fg: p.foreground, focus: s.focus }
}

type PartLike = {
  rect: Rect
  props: PasswordInputProps
  focused: boolean
  core: { id: string }
  state: { cursor: number }
}

export const PasswordInput = definePrimitive({
  name: 'password-input',
  state: (context: PrimitiveContext<PasswordInputProps>) => ({
    cursor: context.props().value.length,
  }),
  api: (context) => ({
    toggle() {
      const props = context.props()
      if (props.disabled || props.inert) return false
      flash(`${context.id}/toggle`)
      props.onVisibleChange?.(!props.visible)
      return true
    },
  }),
  agent: (root) => ({
    // The password itself is never told to an agent: secret.
    state: {
      visible: root.props.visible,
      filled: root.props.value.length > 0,
      invalid: !!root.props.invalid,
    },
    items: [],
    actions: { toggle: () => (root.api.toggle() ? '' : 'disabled') },
  }),
  slots: (slot, Root) => {
    const drawBox = (part: PartLike, r: Rect) => {
      const props = part.props
      const s = liveState(props, part.focused, r, `${part.core.id}/control`)
      if (part.focused) K.typing = true
      const look = inputLook({
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
        hover: s.hover,
        focus: s.focus,
      })
      const row = box(r, look)
      drawLine(
        r,
        row,
        {
          value: props.value,
          cursor: part.focused ? Math.min(part.state.cursor, props.value.length) : 0,
        },
        {
          fg: look.fg,
          bg: look.fill ?? K.p.background,
          focused: part.focused,
          mask: !props.visible,
          pad: 3,
        },
      )
    }
    const drawToggle = (part: PartLike, r: Rect) => {
      const props = part.props
      const s = liveState(props, part.focused, r, `${part.core.id}/toggle`)
      const look = toggleLook({ ...s, disabled: props.disabled })
      const row = box(r, look)
      boxText(r, row, props.visible ? '⊘' : '◉', look.fg, look.fill ?? K.p.background, {
        center: true,
        pad: 1,
      })
    }
    const layout = (r: Rect, props: PasswordInputProps) => {
      let y = r.y
      if (props.label) y++
      const input = { x: r.x, y, columns: r.columns - TOGGLE - 1, rows: 3 }
      const toggle = { x: r.x + r.columns - TOGGLE, y, columns: TOGGLE, rows: 3 }
      return { input, toggle, after: y + 3 }
    }
    const drawField = (part: PartLike) => {
      const props = part.props
      const r = part.rect
      if (props.toggleOnly) return drawToggle(part, r)
      if (props.boxOnly) return drawBox(part, r)
      const { input, after } = layout(r, props)
      if (props.label) fieldLabel(r.x, r.y, props.label, { disabled: props.disabled })
      drawBox(part, input)
      if (props.error && props.invalid) fieldError(r.x, after, props.error, r.columns)
      else if (props.description) fieldDescription(r.x, after, props.description, r.columns)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => tfEdit(part.props, part.state, key),
      mouse: (key) => isClick(key),
      draw: drawField,
    })
    const Still = slot('still', { draw: drawField })
    const Toggle = slot('toggle', {
      focusable: true,
      keys: (key, part) => (isEnter(key) || isSpace(key) ? part.api.toggle() || true : false),
      mouse: (key, part) => (isClick(key) ? part.api.toggle() || true : false),
      draw: (part) => drawToggle(part, part.rect),
    })
    const ToggleStill = slot('toggle-still', { draw: (part) => drawToggle(part, part.rect) })
    return { Root, Control, Still, Toggle, ToggleStill, layout }
  },
})

export function passwordInput(frame: Frame, rect: Rect, props: PasswordInputProps) {
  PasswordInput.Root(frame, props, (root) => {
    const still = props.inert || props.disabled
    if (props.toggleOnly)
      return still ? PasswordInput.ToggleStill(root, rect) : PasswordInput.Toggle(root, rect)
    if (props.boxOnly)
      return still ? PasswordInput.Still(root, rect) : PasswordInput.Control(root, rect)
    // The field draws the box (its label, hint and error with it); the button beside it is its own Tab stop.
    if (still) PasswordInput.Still(root, rect)
    else PasswordInput.Control(root, rect)
    const { toggle } = PasswordInput.layout(rect, props)
    if (still) PasswordInput.ToggleStill(root, toggle)
    else PasswordInput.Toggle(root, toggle)
  })
}
