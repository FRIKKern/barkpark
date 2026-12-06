// menubar: an app's top row of menus at one Tab stop (parts/menubar). Left and Right move between
// the triggers, Down or Enter opens a menu at its first item, Right (Left) in an open menu opens the
// next (previous) one, Escape closes it with focus back on its trigger; a disabled trigger takes
// focus, says it is disabled and opens nothing. A trigger is text at rest, --ui-muted-hover under the
// pointer, and open it takes a --ui-foreground edge on --ui-muted, the toolbar's look for a toggle on.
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
  isClick,
  isEnter,
  isEscape,
  isSpace,
  K,
  liveState,
  type Size,
} from '../common.ts'
import { box, type BoxLook, faded, put } from '../paint.ts'
import { drawList, listRect, listWidth, type MenuItem, stepList } from './menu.ts'

export interface MenubarMenu {
  value: string
  label: string
  disabled?: boolean
  items: readonly MenuItem[]
}

export interface MenubarProps extends Common {
  menus: readonly MenubarMenu[]
  onChoose?: (menu: string, value: string) => void
}

interface MenubarState {
  active: number
  open: boolean
  highlighted: number
}

const GAP = 1
const triggerWidth = (label: string) => widthOf(label) + 4

export function menubarSize(props: { menus: readonly { label: string }[] }): Size {
  return { columns: props.menus.reduce((n, m) => n + triggerWidth(m.label) + GAP, -GAP), rows: 1 }
}

/** One trigger's look: text at rest, hover fill, the open edge, disabled faded. */
export function menubarTriggerLook(s: {
  hover?: boolean
  open?: boolean
  disabled?: boolean
  focus?: boolean
}): BoxLook {
  const p = K.p
  if (s.disabled)
    return { fill: null, edge: null, fg: faded(p.foreground, p.background), focus: s.focus }
  if (s.open) return { fill: p.muted, edge: p.foreground, fg: p.foreground, focus: s.focus }
  if (s.hover) return { fill: p.mutedHover, edge: null, fg: p.foreground, focus: s.focus }
  return { fill: null, edge: null, fg: p.foreground, focus: s.focus }
}

export function drawMenubarTrigger(r: Rect, label: string, look: BoxLook) {
  const p = K.p
  box(r, look)
  const bg = look.focus ? (look.fill ?? p.background) : (look.fill ?? p.background)
  put(r.x + 2, r.y, label, { fg: look.fg, bg })
}

export const Menubar = definePrimitive({
  name: 'menubar',
  state: (_c: PrimitiveContext<MenubarProps>): MenubarState => ({
    active: 0,
    open: false,
    highlighted: 0,
  }),
  api: (context, state) => {
    const menus = () => context.props().menus
    function openAt(index: number) {
      state.active = index
      const m = menus()[index]
      if (!m || m.disabled) {
        state.open = false
        return
      }
      state.open = true
      state.highlighted = 0
    }
    function move(dir: number) {
      const n = menus().length
      const next = (state.active + dir + n) % n
      if (state.open) openAt(next)
      else state.active = next
    }
    function keys(key: Key) {
      if (context.props().inert) return false
      if (key.name === 'right') return (move(1), true)
      if (key.name === 'left') return (move(-1), true)
      if (key.name === 'home' && !state.open) return ((state.active = 0), true)
      if (key.name === 'end' && !state.open) return ((state.active = menus().length - 1), true)
      const menu = menus()[state.active]
      if (!state.open) {
        if (isEnter(key) || isSpace(key) || key.name === 'down') return (openAt(state.active), true)
        return false
      }
      if (isEscape(key)) return ((state.open = false), true)
      if (isEnter(key) || isSpace(key)) {
        const item = menu.items[state.highlighted]
        if (item && !item.disabled) {
          state.open = false
          context.props().onChoose?.(menu.value, item.value)
        }
        return true
      }
      const next = stepList(menu.items, state.highlighted, key, false)
      if (next !== null) state.highlighted = next
      return true
    }
    return { keys, openAt, close: () => (state.open = false) }
  },
  agent: (root) => ({
    state: { active: root.props.menus[root.state.active]?.value ?? '', open: root.state.open },
    items: root.props.menus.map((m) => ({ value: m.value, label: m.label })),
    actions: {
      open: (args) => {
        const at = root.props.menus.findIndex((m) => m.value === args[0])
        if (at < 0) return `no menu "${args[0]}"`
        if (root.props.menus[at].disabled) return `"${args[0]}" is disabled`
        root.api.openAt(at)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: MenubarProps
      focused: boolean
      core: { id: string }
      state: MenubarState
    }) => {
      const props = part.props
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      if (part.state.open && !part.focused) part.state.open = false
      let x = part.rect.x
      let anchor: Rect | null = null
      props.menus.forEach((m, i) => {
        const r: Rect = { x, y: part.rect.y, columns: triggerWidth(m.label), rows: 1 }
        const active = i === part.state.active
        const open = active && part.state.open
        const hover =
          !props.inert && K.pointer.y === r.y && K.pointer.x >= r.x && K.pointer.x < r.x + r.columns
        drawMenubarTrigger(
          r,
          m.label,
          menubarTriggerLook({
            hover,
            open,
            disabled: m.disabled,
            focus: s.focus && active && !open,
          }),
        )
        if (open) anchor = r
        x += r.columns + GAP
      })
      if (anchor && K.clip.columns > 0) {
        const a: Rect = anchor
        const menu = props.menus[part.state.active]
        const state = part.state
        K.layers.push(() => {
          const r = listRect(a, listWidth(menu.items, 14), menu.items.length)
          drawList(r, menu.items, { highlighted: state.highlighted, above: r.y < a.y })
        })
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => part.api.keys(key),
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        let x = part.rect.x
        for (let i = 0; i < part.props.menus.length; i++) {
          const w = triggerWidth(part.props.menus[i].label)
          if (key.mouse.x >= x && key.mouse.x < x + w) {
            if (part.state.open && part.state.active === i) part.api.close()
            else part.api.openAt(i)
            return true
          }
          x += w + GAP
        }
        return false
      },
      draw,
    })
    return { Root, Control }
  },
})

export function menubar(frame: Frame, rect: Rect, props: MenubarProps) {
  Menubar.Root(frame, props, (root) => Menubar.Control(root, rect))
}
