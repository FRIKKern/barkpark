// tabs: switches between panels in one place, across or down (parts/tabs): the selected tab marked by
// its indicator, an edge in --ui-primary under it (beside it, down), on the list's --ui-border line;
// a disabled tab takes focus but is never selected. One Tab stop; Left and Right (Up and Down when
// down) move and select, Home and End go to the ends. Not a knit box: the ring is drawn outside.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
  wrap,
} from 'tui'
import { type Common, flash, isClick, K, liveState, type Size } from '../common.ts'
import { faded, put, ringAround } from '../paint.ts'

export interface TabItem {
  value: string
  label: string
  panel?: string
  disabled?: boolean
  pin?: string
}

export interface TabsProps extends Common {
  items: TabItem[]
  value: string
  orientation?: 'horizontal' | 'vertical'
  onValueChange?: (value: string) => void
  /** Columns the panel's words may take. */
  panelWidth?: number
}

const tabWidth = (t: TabItem) => widthOf(t.label) + 2

export function tabsSize(props: TabsProps): Size {
  const panelW = props.panelWidth ?? 40
  const hasPanel = props.items.some((t) => t.panel)
  if (props.orientation === 'vertical') {
    const listW = Math.max(...props.items.map(tabWidth)) + 3
    return { columns: listW + 3 + panelW, rows: props.items.length * 2 - 1 }
  }
  const listW = props.items.reduce((n, t) => n + tabWidth(t) + 1, -1)
  return { columns: Math.max(listW, hasPanel ? panelW : 0), rows: hasPanel ? 4 : 2 }
}

export const Tabs = definePrimitive({
  name: 'tabs',
  state: (_context: PrimitiveContext<TabsProps>) => ({ at: '' }),
  api: (context, state) => {
    const api = {
      /** The tab the keys are on: a disabled tab can hold it, as UI SDK lets it take focus. */
      current() {
        const props = context.props()
        return props.items.some((t) => t.value === state.at) ? state.at : props.value
      },
      move(to: (index: number, count: number) => number, key: Key | null) {
        const props = context.props()
        const items = props.items
        const i = items.findIndex((t) => t.value === api.current())
        const next = items[Math.max(0, Math.min(items.length - 1, to(i, items.length)))]
        state.at = next.value
        if (!next.disabled && next.value !== props.value) props.onValueChange?.(next.value)
        flash(`${context.id}/control`)
        return true
      },
    }
    return api
  },
  agent: (root) => ({
    state: { value: root.props.value },
    items: root.props.items.map((t) => ({ value: t.value, label: t.label })),
    actions: {
      open: (args) => {
        const t = root.props.items.find((x) => x.value === args[0])
        if (!t || t.disabled) return `cannot open "${args[0]}"`
        root.props.onValueChange?.(t.value)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: TabsProps
      focused: boolean
      core: { id: string }
      api: { current: () => string }
    }) => {
      const props = part.props
      const p = K.p
      const bg = p.background
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const at = part.api.current()
      const { x, y } = part.rect
      const vertical = props.orientation === 'vertical'
      const listW = vertical ? Math.max(...props.items.map(tabWidth)) + 3 : 0
      const look = (t: TabItem) => {
        const pins = (t.pin ?? '').split(/\s+/)
        const here = t.value === at
        const focus = pins.includes('focus-visible') || (here && s.focus && !props.inert)
        const hover = pins.includes('hover') || (here && s.hover && !props.inert)
        const selected = t.value === props.value
        let fg = selected || (hover && !t.disabled) ? p.foreground : p.mutedForeground
        if (t.disabled) fg = faded(fg, bg)
        return { focus, selected, fg }
      }
      if (vertical) {
        props.items.forEach((t, i) => {
          const ty = y + i * 2
          const l = look(t)
          // The list's edge down its start, and the indicator on it beside the selected tab.
          put(x, ty, l.selected ? '┃' : '│', { fg: l.selected ? p.primary : p.border, bg })
          if (i < props.items.length - 1) put(x, ty + 1, '│', { fg: p.border, bg })
          put(x + 3, ty, t.label, { fg: l.fg, bg })
          if (l.focus) ringAround({ x: x + 2, y: ty, columns: tabWidth(t), rows: 1 })
        })
        const open = props.items.find((t) => t.value === props.value)
        const pw = Math.max(10, part.rect.columns - listW - 3)
        wrap(open?.panel ?? '', pw).forEach((line, i) =>
          put(x + listW + 3, y + i, line, { fg: p.foreground, bg }),
        )
        return
      }
      let tx = x
      const listW2 = props.items.reduce((n, t) => n + tabWidth(t) + 1, -1)
      put(x, y + 1, '─'.repeat(Math.max(0, listW2)), { fg: p.border, bg })
      for (const t of props.items) {
        const w = tabWidth(t)
        const l = look(t)
        put(tx + 1, y, t.label, { fg: l.fg, bg })
        if (l.selected) put(tx, y + 1, '━'.repeat(w), { fg: p.primary, bg })
        if (l.focus) ringAround({ x: tx, y, columns: w, rows: 1 })
        tx += w + 1
      }
      const open = props.items.find((t) => t.value === props.value)
      if (open?.panel)
        put(x, y + 3, wrap(open.panel, part.rect.columns)[0] ?? '', { fg: p.foreground, bg })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        const vertical = part.props.orientation === 'vertical'
        const next = vertical ? 'down' : 'right'
        const prev = vertical ? 'up' : 'left'
        if (key.name === next) return part.api.move((i, n) => (i + 1) % n, key)
        if (key.name === prev) return part.api.move((i, n) => (i - 1 + n) % n, key)
        if (key.name === 'home') return part.api.move(() => 0, key)
        if (key.name === 'end') return part.api.move((_i, n) => n - 1, key)
        return false
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const props = part.props
        let hit: TabItem | undefined
        if (props.orientation === 'vertical') hit = props.items[(key.mouse.y - part.rect.y) / 2]
        else {
          let tx = part.rect.x
          for (const t of props.items) {
            if (key.mouse.y === part.rect.y && key.mouse.x >= tx && key.mouse.x < tx + tabWidth(t))
              hit = t
            tx += tabWidth(t) + 1
          }
        }
        if (hit) {
          part.state.at = hit.value
          if (!hit.disabled) props.onValueChange?.(hit.value)
        }
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function tabs(frame: Frame, rect: Rect, props: TabsProps) {
  Tabs.Root(frame, props, (root) =>
    props.inert ? Tabs.Still(root, rect) : Tabs.Control(root, rect),
  )
}
