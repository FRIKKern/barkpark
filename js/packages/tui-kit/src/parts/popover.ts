// popover: opens a small panel under its trigger, over the page but not modal (parts/popover): a
// title, a short description, an address field and a close button. Enter or Space on the trigger
// opens it with focus on its field, Tab moves on to the close button, and Escape or the close button
// closes it with focus back on the trigger; focus leaving it any other way closes it too.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
  wrap,
} from 'tui'
import {
  type Common,
  isClick,
  isEnter,
  isEscape,
  isSpace,
  K,
  liveState,
  type Size,
} from '../common.ts'
import { drawLine, editLine, fieldLabel, inputLook, type Line } from '../field.ts'
import { box, boxText, panel, put, shadow } from '../paint.ts'
import { buttonLook } from './button.ts'

export interface PopoverProps extends Common {
  label: string
  title: string
  description: string
  fieldLabel: string
  placeholder: string
  /** The address, controlled, so it survives the panel closing and the page scrolling. */
  value: Line
  onValueChange: (line: Line) => void
  open: boolean
  onOpenChange: (open: boolean) => void
}

export function popoverTriggerSize(props: { label: string }): Size {
  return { columns: widthOf(props.label) + 6, rows: 3 }
}

const PANEL_W = 40

export const Popover = definePrimitive({
  name: 'popover',
  state: (_c: PrimitiveContext<PopoverProps>) => ({}),
  api: (context) => {
    const id = context.id
    return {
      open() {
        context.props().onOpenChange(true)
        K.frame.focused = `${id}/address`
        context.redraw()
      },
      close(back: boolean) {
        context.props().onOpenChange(false)
        if (back) K.frame.focused = `${id}/trigger`
        context.redraw()
      },
    }
  },
  agent: (root) => ({
    state: { open: root.props.open, value: root.props.value.value },
    items: [],
    actions: { open: () => (root.api.open(), ''), close: () => (root.api.close(true), '') },
  }),
  slots: (slot, Root) => {
    const Trigger = slot('trigger', {
      focusable: true,
      keys: (key, part) => {
        if (isEnter(key) || isSpace(key)) {
          if (part.props.open) part.api.close(true)
          else part.api.open()
          return true
        }
        if (isEscape(key) && part.props.open) return (part.api.close(true), true)
        return false
      },
      mouse: (key, part) =>
        isClick(key) ? (part.props.open ? part.api.close(true) : part.api.open(), true) : false,
      draw: (part) => {
        const props = part.props
        const s = liveState(props, part.focused, part.rect, `${part.core.id}/trigger`)
        const look = buttonLook('secondary', { hover: s.hover, active: s.active })
        look.focus = s.focus
        const row = box(part.rect, look)
        boxText(
          part.rect,
          row,
          props.label,
          look.fg,
          look.focus ? K.p.background : (look.fill ?? K.p.background),
          { center: true },
        )
      },
    })
    const Still = slot('still', {
      draw: (part) => {
        const props = part.props
        const s = liveState(props, false, part.rect, '')
        const look = buttonLook('secondary', { hover: s.hover || props.open, active: s.active })
        look.focus = s.focus
        const row = box(part.rect, look)
        boxText(
          part.rect,
          row,
          props.label,
          look.fg,
          look.focus ? K.p.background : (look.fill ?? K.p.background),
          { center: true },
        )
      },
    })
    const Address = slot('address', {
      focusable: true,
      keys: (key: Key, part) => {
        if (isEscape(key)) return (part.api.close(true), true)
        const next = editLine(part.props.value, key)
        if (next) return (part.props.onValueChange(next), true)
        return false
      },
      draw: (part) => {
        const props = part.props
        const s = liveState(props, part.focused, part.rect, `${part.core.id}/address`)
        if (part.focused) K.typing = true
        const look = inputLook({ hover: s.hover, focus: s.focus })
        const row = box(part.rect, look)
        drawLine(part.rect, row, props.value, {
          placeholder: props.placeholder,
          fg: look.fg,
          bg: look.focus ? K.p.background : (look.fill ?? K.p.background),
          focused: part.focused,
          pad: 3,
        })
      },
    })
    const Close = slot('close', {
      focusable: true,
      keys: (key, part) => {
        if (isEnter(key) || isSpace(key) || isEscape(key)) return (part.api.close(true), true)
        return false
      },
      mouse: (key, part) => (isClick(key) ? (part.api.close(true), true) : false),
      draw: (part) => {
        const s = liveState(part.props, part.focused, part.rect, `${part.core.id}/close`)
        const look = buttonLook('secondary', { hover: s.hover, active: s.active })
        look.focus = s.focus
        const row = box(part.rect, look)
        boxText(
          part.rect,
          row,
          '✕',
          look.fg,
          look.focus ? K.p.background : (look.fill ?? K.p.background),
          { center: true },
        )
      },
    })
    return { Root, Trigger, Still, Address, Close }
  },
})

/** The panel under its trigger: drawn from a layer, after the page, with its field and close button. */
export function popoverRect(anchor: Rect, description: string): Rect {
  const screen = K.frame.rect
  const columns = Math.min(PANEL_W, screen.columns - 2)
  const rows = 2 + 1 + 1 + wrap(description, columns - 12).length + 1 + 1 + 3 + 1
  const below = anchor.y + anchor.rows
  const y = below + rows <= screen.rows - 1 ? below : Math.max(0, anchor.y - rows)
  return { x: Math.max(0, Math.min(anchor.x, screen.columns - columns - 1)), y, columns, rows }
}

export function popover(frame: Frame, rect: Rect, props: PopoverProps) {
  Popover.Root(frame, props, (root) => {
    if (props.inert) return Popover.Still(root, rect)
    // Focus left the panel some other way than its own keys (Tab past the close button, a click): it closes.
    const id = root.core.id
    const inside = [`${id}/address`, `${id}/close`, `${id}/trigger`]
    if (props.open && !inside.includes(frame.focused)) props.onOpenChange(false)
    Popover.Trigger(root, rect)
    if (!props.open) return
    const visible = K.clip.columns > 0
    K.layers.push(() => {
      const clip = K.clip
      if (!visible) K.clip = { x: 0, y: 0, columns: 0, rows: 0 }
      const p = K.p
      const r = popoverRect(rect, props.description)
      if (r.y >= rect.y + rect.rows) shadow(r)
      panel(r, p.input, p.background)
      const x = r.x + 3
      const w = r.columns - 6
      put(x, r.y + 2, props.title, { fg: p.foreground, bg: p.background, bold: true })
      const lines = wrap(props.description, w - 6)
      lines.forEach((l, i) => put(x, r.y + 3 + i, l, { fg: p.mutedForeground, bg: p.background }))
      const fy = r.y + 4 + lines.length
      fieldLabel(x, fy, props.fieldLabel)
      Popover.Address(root, { x: x - 1, y: fy + 1, columns: w + 2, rows: 3 })
      Popover.Close(root, { x: r.x + r.columns - 7, y: r.y + 1, columns: 5, rows: 3 })
      K.clip = clip
    })
  })
}

/** The close button alone, as the pinned row shows it. */
export function popoverCloseSize(): Size {
  return { columns: 5, rows: 3 }
}
