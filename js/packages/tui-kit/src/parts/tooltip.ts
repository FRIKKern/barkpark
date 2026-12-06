// tooltip: names a button in a short label over the page, with its key shortcut where it has one
// (parts/tooltip). Shown at once when the button takes focus by Tab or comes under the pointer (the
// showroom's delay="0"), hidden by Escape with focus kept on the button, or when focus or the pointer
// moves on. The label is UI SDK's: the ink as its ground and the paper as its words.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, widthOf } from 'tui'
import { type Common, isEscape, K, liveState, type Size } from '../common.ts'
import { blend } from '../theme.ts'
import { box, put } from '../paint.ts'
import { buttonLook } from './button.ts'

export interface TooltipProps extends Common {
  /** The trigger's face: an icon glyph. */
  icon: string
  /** How the icon is set: B is bold, I italic, as the format bar's icons draw them. */
  iconStyle?: 'bold' | 'italic'
  /** The label. */
  label: string
  /** UI SDK's shortcut (mod+b), written for the platform: ⌘B on a Mac. */
  shortcut?: string
}

interface TooltipState {
  /** Escape hid it; it stays hidden until focus and the pointer have left. */
  dismissed: boolean
}

export function tooltipSize(): Size {
  return { columns: 5, rows: 3 }
}

/** UI SDK writes a shortcut for the platform: a Mac's symbols. */
export function platformShortcut(shortcut: string) {
  return shortcut
    .split('+')
    .map((k) =>
      k === 'mod'
        ? '⌘'
        : k === 'shift'
          ? '⇧'
          : k === 'alt'
            ? '⌥'
            : k === 'ctrl'
              ? '⌃'
              : k.toUpperCase(),
    )
    .join('')
}

export const Tooltip = definePrimitive({
  name: 'tooltip',
  state: (_c: PrimitiveContext<TooltipProps>): TooltipState => ({ dismissed: false }),
  api: (_context, state) => ({ dismiss: () => (state.dismissed = true) }),
  agent: (root) => ({
    state: { label: root.props.label, shortcut: root.props.shortcut ?? '' },
    items: [],
    actions: {},
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: TooltipProps
      focused: boolean
      core: { id: string }
      state: TooltipState
    }) => {
      const props = part.props
      const p = K.p
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const look = buttonLook('secondary', { hover: s.hover, active: s.active })
      look.focus = s.focus
      const row = box(part.rect, look)
      const bg = look.focus ? p.background : (look.fill ?? p.background)
      put(part.rect.x + 2, row, props.icon, {
        fg: look.fg,
        bg,
        bold: props.iconStyle === 'bold',
        italic: props.iconStyle === 'italic',
      })
      const live = !props.inert
      const pointer = live && s.hover
      if (!part.focused && !pointer) part.state.dismissed = false
      if (live && (part.focused || pointer) && !part.state.dismissed && K.clip.columns > 0) {
        const anchor = part.rect
        K.layers.push(() => drawTip(anchor, props.label, props.shortcut))
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        if (isEscape(key) && !part.state.dismissed) return (part.api.dismiss(), true)
        return false
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/** The label over its button: a one-row box in the ink, centred, under the button when there is no room above. */
export function drawTip(anchor: Rect, label: string, shortcut?: string) {
  const p = K.p
  const keys = shortcut ? platformShortcut(shortcut) : ''
  const words = keys ? `${label}  ${keys}` : label
  const w = widthOf(words) + 4
  const screen = K.frame.rect
  // Centred on its button, kept inside the page's main column (UI SDK shifts a tooltip to stay in view).
  const area = K.area.columns ? K.area : screen
  const x = Math.max(
    area.x,
    Math.min(anchor.x + Math.floor((anchor.columns - w) / 2), area.x + area.columns - w),
  )
  const y = anchor.y - 1 >= screen.y ? anchor.y - 1 : anchor.y + anchor.rows
  const r = { x, y, columns: w, rows: 1 }
  box(r, { fill: p.foreground, edge: null, fg: p.background }, 'square')
  const at = put(x + 2, y, label, { fg: p.background, bg: p.foreground })
  if (keys) put(at + 2, y, keys, { fg: blend(p.background, p.foreground, 0.7), bg: p.foreground })
}

export function tooltip(frame: Frame, rect: Rect, props: TooltipProps) {
  Tooltip.Root(frame, props, (root) =>
    props.inert ? Tooltip.Still(root, rect) : Tooltip.Control(root, rect),
  )
}
