// menu: runs one action from a list that opens over the page (parts/menu). Enter, Space or Down on
// the trigger opens it at its first item; the arrows move through the items and stop on a disabled
// one, where Enter chooses nothing; Enter on another item chooses it, and Escape closes the list,
// each with focus back on the trigger. The list takes the text field's --ui-input edge; the item the
// keys are on takes the quiet --bark-highlight fill, never an edge bar.
//
// Also the list every overlay part here shares (menubar, select): where it opens, how it is drawn,
// and how the arrows walk it.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  truncate,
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
  typed,
} from '../common.ts'
import { box, boxText, faded, fill, listRow, panel, put, ringAround, shadow } from '../paint.ts'
import { buttonLook } from './button.ts'

export interface MenuItem {
  value: string
  label: string
  disabled?: boolean
}

// ------------------------------------------------------------------------------------------------
// The shared list.

/** Where a list of `rows` rows and `columns` wide opens from `anchor`: under it, or over it when the screen has no room. */
export function listRect(anchor: Rect, columns: number, rows: number): Rect {
  const screen = K.frame.rect
  const h = rows + 2
  const below = anchor.y + anchor.rows
  const y = below + h <= screen.y + screen.rows - 1 ? below : Math.max(screen.y, anchor.y - h)
  const x = Math.max(0, Math.min(anchor.x, screen.columns - columns - 1))
  return { x, y, columns, rows: h }
}

/** The list's width: its longest words, the room for a chosen dot, and at least `min`. */
export function listWidth(items: readonly MenuItem[], min = 0) {
  return Math.max(min, ...items.map((i) => widthOf(i.label) + 6))
}

/** Draws an open list: the --ui-input edge, the ground, a shadow, and its rows. */
export function drawList(
  r: Rect,
  items: readonly MenuItem[],
  o: { highlighted: number; selected?: string; empty?: string; above?: boolean },
) {
  const p = K.p
  // The shadow falls below a list; one opened over its trigger casts none, so the trigger stays whole.
  if (!o.above) shadow(r)
  panel(r, p.input, p.background)
  if (!items.length && o.empty) {
    put(r.x + 2, r.y + 1, truncate(o.empty, r.columns - 4), { fg: p.foreground, bg: p.background })
    return
  }
  items.forEach((item, i) => {
    listRow({ x: r.x + 1, y: r.y + 1 + i, columns: r.columns - 2, rows: 1 }, item.label, {
      highlighted: i === o.highlighted,
      disabled: item.disabled,
      selected: o.selected === item.value,
      bg: p.background,
    })
  })
}

/** Where an arrow key moves in a list: stopping on disabled items (a menu), or passing over them (a select). */
export function stepList(
  items: readonly MenuItem[],
  at: number,
  key: Key,
  passDisabled: boolean,
): number | null {
  const n = items.length
  if (!n) return null
  const ok = (i: number) => !passDisabled || !items[i].disabled
  const walk = (from: number, dir: number) => {
    for (let s = 1; s <= n; s++) {
      const i = (((from + dir * s) % n) + n) % n
      if (ok(i)) return i
    }
    return from
  }
  if (key.name === 'down') return walk(at < 0 ? -1 : at, 1)
  if (key.name === 'up') return walk(at < 0 ? 0 : at, -1)
  if (key.name === 'home') return walk(-1, 1)
  if (key.name === 'end') return walk(0, -1)
  if (typed(key) && key.text !== ' ') {
    const letter = key.text.toLowerCase()
    for (let s = 1; s <= n; s++) {
      const i = (((at + s) % n) + n) % n
      if (ok(i) && items[i].label.toLowerCase().startsWith(letter)) return i
    }
    return at
  }
  return null
}

/** A single item as the pinned rows show it: at rest, under the pointer, reached by the keys (its ring). */
export function menuItemSize(label: string): Size {
  return { columns: widthOf(label) + 4, rows: 1 }
}

export function drawMenuItem(
  r: Rect,
  label: string,
  o: { highlighted?: boolean; disabled?: boolean; focus?: boolean },
) {
  const p = K.p
  const bg = o.highlighted && !o.disabled ? p.highlight : p.background
  fill(r, bg)
  put(r.x + 2, r.y, label, {
    fg: o.disabled ? faded(p.foreground, p.background) : p.foreground,
    bg,
  })
  if (o.focus) ringAround(r)
}

// ------------------------------------------------------------------------------------------------
// The menu.

export interface MenuProps extends Common {
  /** The trigger's words. */
  label: string
  items: readonly MenuItem[]
  /** UI SDK's action event: the chosen item's value. */
  onChoose?: (value: string) => void
  /** Pinned open (data-open on a pinned trigger): drawn as UI SDK draws an open trigger. */
  open?: boolean
}

interface MenuState {
  open: boolean
  highlighted: number
}

export function menuTriggerSize(props: { label: string }): Size {
  return { columns: widthOf(props.label) + 6, rows: 3 }
}

export const Menu = definePrimitive({
  name: 'menu',
  state: (_c: PrimitiveContext<MenuProps>): MenuState => ({ open: false, highlighted: 0 }),
  api: (context, state) => {
    const items = () => context.props().items
    function open(at = 0) {
      state.open = true
      state.highlighted = at
      context.redraw()
    }
    function close() {
      state.open = false
      context.redraw()
    }
    function choose() {
      const item = items()[state.highlighted]
      if (!item || item.disabled) return false
      close()
      context.props().onChoose?.(item.value)
      return true
    }
    function keys(key: Key) {
      const props = context.props()
      if (props.disabled || props.inert) return false
      if (!state.open) {
        if (isEnter(key) || isSpace(key) || key.name === 'down') return (open(0), true)
        if (key.name === 'up') return (open(items().length - 1), true)
        return false
      }
      if (isEscape(key)) return (close(), true)
      if (key.name === 'tab') return (close(), false)
      if (isEnter(key) || isSpace(key)) return (choose(), true)
      const next = stepList(items(), state.highlighted, key, false)
      if (next !== null) {
        state.highlighted = next
        return true
      }
      return true
    }
    return { open, close, choose, keys, isOpen: () => state.open }
  },
  agent: (root) => ({
    state: {
      open: root.state.open,
      highlighted: root.props.items[root.state.highlighted]?.value ?? '',
    },
    items: root.props.items.map((i) => ({ value: i.value, label: i.label })),
    actions: {
      open: () => (root.api.open(), ''),
      choose: (args) => {
        const at = root.props.items.findIndex((i) => i.value === args[0])
        if (at < 0) return `no item "${args[0]}"`
        if (root.props.items[at].disabled) return `"${args[0]}" is disabled`
        root.state.highlighted = at
        root.api.choose()
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: MenuProps
      focused: boolean
      core: { id: string }
      state: MenuState
    }) => {
      const props = part.props
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      // Focus gone (Tab, a click elsewhere): the list closes, as UI SDK closes it when focus leaves.
      if (part.state.open && !part.focused) part.state.open = false
      // Open, the trigger draws data-open, the look it has under the pointer.
      const look = buttonLook('secondary', {
        hover: s.hover || part.state.open || props.open === true,
        active: s.active,
        disabled: props.disabled,
      })
      // With the list open, focus is on its item: the trigger keeps no ring of its own.
      look.focus = s.focus && !part.state.open
      const row = box(part.rect, look)
      boxText(
        part.rect,
        row,
        props.label,
        look.fg,
        look.focus ? K.p.background : (look.fill ?? K.p.background),
        { center: true },
      )
      if (part.state.open && K.clip.columns > 0) {
        const anchor = part.rect
        const items = props.items
        const state = part.state
        K.layers.push(() => {
          const r = listRect(anchor, listWidth(items, 16), items.length)
          drawList(r, items, { highlighted: state.highlighted, above: r.y < anchor.y })
        })
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => part.api.keys(key),
      mouse: (key, part) => {
        if (!isClick(key)) return false
        if (part.state.open) part.api.close()
        else part.api.open(0)
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function menu(frame: Frame, rect: Rect, props: MenuProps) {
  Menu.Root(frame, props, (root) =>
    props.inert || props.disabled ? Menu.Still(root, rect) : Menu.Control(root, rect),
  )
}
