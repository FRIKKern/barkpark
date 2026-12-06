// App blocks the Studio TUI needs and the kit does not have yet: a focusable list pane (Zone), a
// focusable chip group (Chips), a click target (Hit) and a trapped overlay (Popup). Each is a tui
// primitive, so Tab, focus and the mouse go through tui itself. Candidates to move into the kit.
import { definePrimitive, type Frame, type Key, type Rect } from 'tui'

const isEnter = (k: Key) => k.name === 'enter' && !k.ctrl && !k.alt
const typedChar = (k: Key, started = false) =>
  k.name === 'char' && !k.ctrl && !k.alt && k.text.length > 0 && (started || k.base !== 'space')

// ------------------------------------------------------------------------------------------------
// Zone: a list pane. Arrows move, Enter or → opens, typing filters, Backspace edits the filter.

export interface ZoneProps {
  id: string
  label?: string
  count: number
  cursor: number
  onMove: (to: number) => void
  onOpen: (at: number) => void
  onBack?: () => void
  filter?: string
  onFilter?: (q: string) => void
}

/** The wheel scrolls a list three rows a notch, as a list in a browser does, over a row or not. */
function wheel(key: Key, p: ZoneProps) {
  const a = key.mouse?.action
  if (a !== 'scroll-down' && a !== 'scroll-up') return false
  p.onMove(Math.max(0, Math.min(p.count - 1, p.cursor + (a === 'scroll-down' ? 3 : -3))))
  return true
}

export const Zone = definePrimitive({
  name: 'zone',
  state: () => ({}),
  api: () => ({}),
  agent: (root) => ({
    state: { cursor: (root.props as ZoneProps).cursor },
    items: [],
    actions: {},
  }),
  slots: (slot, Root) => {
    const List = slot('list', {
      focusable: true,
      keys: (key: Key, part) => {
        const p = part.props as ZoneProps
        const go = (to: number) => (p.onMove(Math.max(0, Math.min(p.count - 1, to))), true)
        if (key.name === 'down') return go(p.cursor + 1)
        if (key.name === 'up') return go(p.cursor - 1)
        if (key.name === 'home') return go(0)
        if (key.name === 'end') return go(p.count - 1)
        if (key.name === 'pagedown') return go(p.cursor + 8)
        if (key.name === 'pageup') return go(p.cursor - 8)
        if (isEnter(key) || key.name === 'right')
          return p.count > 0 ? (p.onOpen(p.cursor), true) : false
        if (key.name === 'left' && p.onBack) return (p.onBack(), true)
        if (p.onFilter) {
          if (key.name === 'backspace' && p.filter) return (p.onFilter(p.filter.slice(0, -1)), true)
          if (typedChar(key, !!p.filter) && !(key.text === '?' && !p.filter)) {
            const t = key.text === '/' && !p.filter ? '' : key.text
            return (p.onFilter((p.filter ?? '') + t), true)
          }
        }
        return false
      },
      mouse: (key: Key, part) => wheel(key, part.props as ZoneProps),
    })
    const List_mouse = 0
    void List_mouse
    const Row = slot('row', {
      mouse: (key: Key, part) => wheel(key, part.props as ZoneProps),
      press: (part) => {
        const p = part.props as ZoneProps
        const at = Number(part.value)
        p.onMove(at)
        p.onOpen(at)
      },
    })
    return { Root, List, Row }
  },
})

/** Draws a zone: `body` draws its rows and calls `row(rect, index)` for each clickable row. */
export function zone(
  frame: Frame,
  rect: Rect,
  props: ZoneProps,
  body: (row: (r: Rect, at: number) => void) => void,
) {
  Zone.Root(frame, props, (root) =>
    Zone.List(root, rect, () =>
      body((r, at) => Zone.Row(root, r, null, { value: String(at), label: String(at) })),
    ),
  )
}

// ------------------------------------------------------------------------------------------------
// Chips: a row of choices (field groups, Edit/JSON, tools). ←/→ move, Enter or Space chooses.

export interface ChipsProps {
  id: string
  label?: string
  items: readonly { value: string; label: string }[]
  value: string
  onValueChange: (v: string) => void
  focusable?: boolean
}

export const Chips = definePrimitive({
  name: 'chips',
  state: () => ({ at: -1 }),
  api: () => ({}),
  agent: (root) => ({ state: { value: (root.props as ChipsProps).value }, items: [], actions: {} }),
  slots: (slot, Root) => {
    const keys = (key: Key, part: { props: unknown; state: { at: number } }) => {
      const p = part.props as ChipsProps
      const now =
        part.state.at >= 0
          ? part.state.at
          : Math.max(
              0,
              p.items.findIndex((i) => i.value === p.value),
            )
      if (key.name === 'right' || key.name === 'left') {
        part.state.at = Math.max(
          0,
          Math.min(p.items.length - 1, now + (key.name === 'right' ? 1 : -1)),
        )
        p.onValueChange(p.items[part.state.at].value)
        return true
      }
      if (isEnter(key) || key.base === 'space') return (p.onValueChange(p.items[now].value), true)
      return false
    }
    const Group = slot('group', { focusable: true, keys })
    const Still = slot('still', {})
    const Chip = slot('chip', {
      press: (part) => {
        const p = part.props as ChipsProps
        part.state.at = p.items.findIndex((i) => i.value === part.value)
        p.onValueChange(part.value)
      },
    })
    return { Root, Group, Still, Chip }
  },
})

export function chips(
  frame: Frame,
  rect: Rect,
  props: ChipsProps,
  body: (chip: (r: Rect, value: string) => void) => void,
) {
  Chips.Root(frame, props, (root) => {
    const inner = () => body((r, value) => Chips.Chip(root, r, null, { value, label: value }))
    if (props.focusable === false) Chips.Still(root, rect, inner)
    else Chips.Group(root, rect, inner)
  })
}

// ------------------------------------------------------------------------------------------------
// Hit: one click target that is not a Tab stop (a tool, a ⋯, a pane title). Keys reach the same
// action another way (a chip group, the command palette or a shortcut), which the footer names.

export const Hit = definePrimitive({
  name: 'hit',
  state: () => ({}),
  api: () => ({}),
  slots: (slot, Root) => {
    const Target = slot('target', {
      press: (part) => (part.props as { onPress: () => void }).onPress(),
    })
    return { Root, Target }
  },
})

export function hit(frame: Frame, rect: Rect, id: string, onPress: () => void) {
  Hit.Root(frame, { id, onPress } as never, (root) =>
    Hit.Target(root, rect, null, { value: id, label: id }),
  )
}

// ------------------------------------------------------------------------------------------------
// Popup: a trapped overlay with a list (menus, the command palette, help, confirms). Arrows move,
// Enter runs, typing filters when it has a query, Esc or a click outside closes.

export interface PopupProps {
  id: string
  count: number
  cursor: number
  onMove: (to: number) => void
  onRun: (at: number) => void
  onClose: () => void
  query?: string
  onQuery?: (q: string) => void
}

export const Popup = definePrimitive({
  name: 'popup',
  state: () => ({}),
  api: () => ({}),
  slots: (slot, Root) => {
    const Backdrop = slot('backdrop', {
      trap: true,
      mouse: (key: Key, part) => {
        if (key.mouse?.action === 'press') (part.props as PopupProps).onClose()
        return true
      },
    })
    const Box = slot('box', {
      focusable: true,
      keys: (key: Key, part) => {
        const p = part.props as PopupProps
        const go = (to: number) => (p.onMove(Math.max(0, Math.min(p.count - 1, to))), true)
        if (key.name === 'escape') return (p.onClose(), true)
        if (key.name === 'down' || (key.name === 'tab' && !key.shift)) return go(p.cursor + 1)
        if (key.name === 'up' || key.name === 'tab') return go(p.cursor - 1)
        if (isEnter(key)) return p.count > 0 ? (p.onRun(p.cursor), true) : true
        if (p.onQuery) {
          if (key.name === 'backspace') return (p.onQuery((p.query ?? '').slice(0, -1)), true)
          if (key.name === 'char' && !key.ctrl && !key.alt)
            return (p.onQuery((p.query ?? '') + key.text), true)
        }
        return true // a popup takes every key while open
      },
      mouse: () => true,
    })
    const Item = slot('item', {
      press: (part) => {
        const p = part.props as PopupProps
        p.onMove(Number(part.value))
        p.onRun(Number(part.value))
      },
    })
    return { Root, Backdrop, Box, Item }
  },
})

/** Draws a popup over the screen: the backdrop takes outside clicks; `body` draws the box and items. */
export function popup(
  frame: Frame,
  box: Rect,
  props: PopupProps,
  body: (item: (r: Rect, at: number) => void) => void,
) {
  // Each slot is drawn inside the one before it (backdrop, box, items), so all of them sit inside
  // the trap: under a trap, tui gives keys and clicks only to trapped parts.
  Popup.Root(frame, props, (root) =>
    Popup.Backdrop(root, frame.rect, (bd) =>
      Popup.Box(bd as never, box, (bx) =>
        body((r, at) => Popup.Item(bx as never, r, null, { value: String(at), label: String(at) })),
      ),
    ),
  )
}

// ------------------------------------------------------------------------------------------------
// Scroll: the wheel over an area scrolls it (a form, a long list). Not a Tab stop.

export const Scroll = definePrimitive({
  name: 'scroll',
  state: () => ({}),
  api: () => ({}),
  slots: (slot, Root) => {
    const Area = slot('area', {
      mouse: (key: Key, part) => {
        const on = (part.props as { onScroll: (d: number) => void }).onScroll
        if (key.mouse?.action === 'scroll-down') return (on(3), true)
        if (key.mouse?.action === 'scroll-up') return (on(-3), true)
        return false
      },
    })
    return { Root, Area }
  },
})

export function scrollArea(frame: Frame, rect: Rect, id: string, onScroll: (d: number) => void) {
  Scroll.Root(frame, { id, onScroll } as never, (root) => Scroll.Area(root, rect))
}
