// toolbar: the editor's format bar (parts/toolbar): toggles, buttons and a link in groups split by a
// separator, one Tab stop, the arrow keys, Home and End moving between its controls and stopping on a
// disabled one, Space turning a toggle on and off; with a disabled toolbar. Each control is a knit
// box: words alone at rest, --ui-muted-hover under the pointer, a toggle that is on the primary fill
// with its paired words (--ui-primary-hover under the pointer), as a toggle alone is; a disabled one
// that is on keeps --ui-muted with a --ui-foreground edge, faded. The ring is drawn inside the box.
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
import { box, type BoxLook, boxText, faded, put } from '../paint.ts'

export interface ToolbarItem {
  kind: 'toggle' | 'button' | 'link' | 'separator'
  value: string
  label: string
  disabled?: boolean
  pin?: string
}

export interface ToolbarProps extends Common {
  items: ToolbarItem[]
  /** The toggles that are on. */
  pressed: string[]
  onPressedChange?: (value: string, on: boolean) => void
  onAction?: (value: string) => void
}

const controlWidth = (i: ToolbarItem, pad = 6) =>
  i.kind === 'separator' ? 1 : widthOf(i.label) + pad

/** The widest padding (6, 4 or 2 cells) at which every control fits in `columns`: a narrow stage keeps the bar on one row. */
function padFor(items: readonly ToolbarItem[], columns: number) {
  for (const pad of [6, 4, 2])
    if (items.reduce((n, i) => n + controlWidth(i, pad) + 1, -1) <= columns) return pad
  return 2
}

export function toolbarSize(props: ToolbarProps): Size {
  return { columns: props.items.reduce((n, i) => n + controlWidth(i) + 1, -1), rows: 3 }
}

/** One control's look in a state. */
export function toolbarLook(s: {
  pressed: boolean
  hover: boolean
  disabled: boolean
  focus: boolean
}): BoxLook {
  const p = K.p
  const fg = s.disabled ? faded(p.foreground, p.background) : p.foreground
  if (s.pressed && !s.disabled)
    return {
      fill: s.hover ? p.primaryHover : p.primary,
      edge: s.hover ? p.primaryHover : p.primary,
      fg: p.primaryForeground,
      focus: s.focus,
    }
  if (s.pressed)
    return {
      fill: s.disabled ? faded(p.muted, p.background) : p.muted,
      edge: s.disabled ? faded(p.foreground, p.background) : p.foreground,
      fg,
      focus: s.focus,
    }
  if (s.hover && !s.disabled) return { fill: p.mutedHover, edge: null, fg, focus: s.focus }
  return { fill: null, edge: null, fg, focus: s.focus }
}

export const Toolbar = definePrimitive({
  name: 'toolbar',
  state: (_context: PrimitiveContext<ToolbarProps>) => ({ at: -1 }),
  api: (context, state) => {
    const controls = () =>
      context
        .props()
        .items.map((it, i) => ({ it, i }))
        .filter((x) => x.it.kind !== 'separator')
    const api = {
      current() {
        const list = controls()
        return list.some((x) => x.i === state.at) ? state.at : (list[0]?.i ?? -1)
      },
      move(to: (index: number, count: number) => number) {
        const list = controls()
        const at = list.findIndex((x) => x.i === api.current())
        state.at = list[Math.max(0, Math.min(list.length - 1, to(at, list.length)))].i
        return true
      },
      activate(key: Key | null) {
        const props = context.props()
        const it = props.items[api.current()]
        if (!it || it.disabled || props.disabled) return false
        flash(`${context.id}/control`)
        if (it.kind === 'toggle')
          props.onPressedChange?.(it.value, !props.pressed.includes(it.value))
        else props.onAction?.(it.value)
        return true
      },
    }
    return api
  },
  agent: (root) => ({
    state: { pressed: root.props.pressed },
    items: root.props.items
      .filter((i) => i.kind !== 'separator')
      .map((i) => ({ value: i.value, label: i.label })),
    actions: {
      press: (args) => {
        const it = root.props.items.find((x) => x.value === args[0])
        if (!it || it.disabled || root.props.disabled) return `cannot press "${args[0]}"`
        if (it.kind === 'toggle')
          root.props.onPressedChange?.(it.value, !root.props.pressed.includes(it.value))
        else root.props.onAction?.(it.value)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: ToolbarProps
      focused: boolean
      core: { id: string }
      api: { current: () => number }
    }) => {
      const props = part.props
      const p = K.p
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const at = part.api.current()
      let x = part.rect.x
      props.items.forEach((it, i) => {
        const w = controlWidth(it, padFor(props.items, part.rect.columns))
        if (it.kind === 'separator') {
          put(x, part.rect.y + 1, '│', { fg: p.border, bg: p.background })
        } else {
          const pins = (it.pin ?? '').split(/\s+/)
          const here = i === at && !props.inert
          const look = toolbarLook({
            pressed: it.kind === 'toggle' && props.pressed.includes(it.value),
            hover: pins.includes('hover') || (here && (s.hover || s.active)),
            disabled: !!(it.disabled || props.disabled),
            focus: pins.includes('focus-visible') || (here && s.focus),
          })
          const r = { x, y: part.rect.y, columns: w, rows: 3 }
          const row = box(r, look)
          boxText(
            r,
            row,
            it.label,
            look.fg,
            look.focus && look.fill === null ? p.background : (look.fill ?? p.background),
            {
              center: true,
              pad: Math.max(1, Math.min(2, Math.floor((w - widthOf(it.label)) / 2))),
            },
          )
        }
        x += w + 1
      })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        if (key.name === 'right') return part.api.move((i) => i + 1)
        if (key.name === 'left') return part.api.move((i) => i - 1)
        if (key.name === 'home') return part.api.move(() => 0)
        if (key.name === 'end') return part.api.move((_i, n) => n - 1)
        if (isSpace(key) || isEnter(key)) return part.api.activate(key) || true
        return false
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        let x = part.rect.x
        part.props.items.forEach((it, i) => {
          const w = controlWidth(it, padFor(part.props.items, part.rect.columns))
          if (it.kind !== 'separator' && key.mouse && key.mouse.x >= x && key.mouse.x < x + w)
            part.state.at = i
          x += w + 1
        })
        part.api.activate(key)
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function toolbar(frame: Frame, rect: Rect, props: ToolbarProps) {
  Toolbar.Root(frame, props, (root) =>
    props.inert || props.disabled ? Toolbar.Still(root, rect) : Toolbar.Control(root, rect),
  )
}
