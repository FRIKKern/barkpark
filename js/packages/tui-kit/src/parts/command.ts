// command: the editor's command palette (parts/command). A search box over the commands in groups,
// filtered by what is typed (the commands that hold it), with an empty line when nothing matches.
// Focus stays in the search box; the arrows move the highlight and pass over a disabled command, and
// Enter runs the highlighted one. A running (pending) command shows UI SDK's three dots, here a spinner.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  truncate,
} from 'tui'
import { type Common, isEnter, K, liveState, type Size } from '../common.ts'
import { drawLine, editLine, inputLook, type Line } from '../field.ts'
import { box, faded, fill, panel, put, spinner } from '../paint.ts'

export interface CommandItem {
  value: string
  label: string
  disabled?: boolean
  pending?: boolean
}

export interface CommandGroup {
  label: string
  items: readonly CommandItem[]
}

export interface CommandProps extends Common {
  groups: readonly CommandGroup[]
  placeholder?: string
  /** The search, controlled. */
  query: Line
  onQueryChange?: (line: Line) => void
  /** The highlighted command's value, controlled; the first enabled match when it is not shown. */
  highlighted?: string
  onHighlight?: (value: string) => void
  onRun?: (value: string, label: string) => void
  empty?: string
  /** Width in cells; the palette's 22rem unless set (a sample is 9.5rem). */
  columns?: number
}

/** The groups narrowed to what holds the query, empty groups left out, as UI SDK filters. */
export function filterGroups(groups: readonly CommandGroup[], query: string) {
  const q = query.trim().toLowerCase()
  return groups
    .map((g) => ({ ...g, items: g.items.filter((i) => !q || i.label.toLowerCase().includes(q)) }))
    .filter((g) => g.items.length)
}

function enabled(groups: readonly CommandGroup[]) {
  return groups.flatMap((g) => g.items).filter((i) => !i.disabled)
}

/** The highlight shown: the controlled one while it is still listed, else the first enabled match. */
export function currentHighlight(props: CommandProps) {
  const list = enabled(filterGroups(props.groups, props.query.value))
  return list.find((i) => i.value === props.highlighted)?.value ?? list[0]?.value ?? ''
}

export function commandSize(props: CommandProps, showGroups = true): Size {
  const groups = filterGroups(props.groups, props.query.value)
  const rows = groups.length
    ? groups.reduce((n, g) => n + g.items.length + (showGroups ? 1 : 0), 0) +
      (showGroups ? groups.length - 1 : 0)
    : 1
  return { columns: props.columns ?? 40, rows: 2 + 3 + rows + 1 }
}

export const Command = definePrimitive({
  name: 'command',
  state: (_c: PrimitiveContext<CommandProps>) => ({}),
  api: (context) => ({
    keys(key: Key) {
      const props = context.props()
      if (props.inert) return false
      const list = enabled(filterGroups(props.groups, props.query.value))
      const at = list.findIndex((i) => i.value === currentHighlight(props))
      if (key.name === 'down' || key.name === 'up') {
        if (!list.length) return true
        const next = list[(at + (key.name === 'down' ? 1 : -1) + list.length) % list.length]
        props.onHighlight?.(next.value)
        return true
      }
      if (isEnter(key)) {
        const item = list[at]
        if (item) props.onRun?.(item.value, item.label)
        return true
      }
      const next = editLine(props.query, key)
      if (next) {
        props.onQueryChange?.(next)
        return true
      }
      return false
    },
  }),
  agent: (root) => ({
    state: { query: root.props.query.value, highlighted: currentHighlight(root.props) },
    items: filterGroups(root.props.groups, root.props.query.value).flatMap((g) =>
      g.items.map((i) => ({ value: i.value, label: i.label })),
    ),
    actions: {
      run: (args) => {
        const item = root.props.groups.flatMap((g) => g.items).find((i) => i.value === args[0])
        if (!item) return `no command "${args[0]}"`
        if (item.disabled) return `"${args[0]}" is disabled`
        root.props.onRun?.(item.value, item.label)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: CommandProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const p = K.p
      const r = part.rect
      panel(r, p.input, p.background)
      const inputRect: Rect = { x: r.x + 1, y: r.y + 1, columns: r.columns - 2, rows: 3 }
      // The whole palette is placed, so the page scrolls it all into view; hover reads the box alone.
      const s = liveState(props, part.focused, r, `${part.core.id}/control`)
      s.hover = s.hover && K.pointer.y >= inputRect.y && K.pointer.y < inputRect.y + 3
      if (part.focused) K.typing = true
      const look = inputLook({ hover: s.hover, focus: s.focus })
      const row = box(inputRect, look)
      drawLine(inputRect, row, props.query, {
        placeholder: props.placeholder,
        fg: look.fg,
        bg: look.focus ? p.background : (look.fill ?? p.background),
        focused: part.focused,
        pad: 3,
      })
      drawGroups({ x: r.x + 1, y: r.y + 4, columns: r.columns - 2, rows: r.rows - 5 }, props, true)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => part.api.keys(key),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/** The list under the box: each group's label in bold, its commands, a hairline between groups. */
export function drawGroups(r: Rect, props: CommandProps, showGroups: boolean) {
  const p = K.p
  const groups = filterGroups(props.groups, props.query.value)
  const hi =
    props.highlighted !== undefined && props.inert ? props.highlighted : currentHighlight(props)
  let y = r.y
  if (!groups.length) {
    put(r.x + 1, y, truncate(props.empty ?? 'No command matches', r.columns - 2), {
      fg: p.foreground,
      bg: p.background,
    })
    return
  }
  groups.forEach((g, gi) => {
    if (showGroups) {
      if (gi > 0) {
        put(r.x - 1, y, `├${'─'.repeat(r.columns)}┤`, { fg: p.input, bg: p.background })
        y++
      }
      put(r.x + 1, y, g.label, { fg: p.foreground, bg: p.background, bold: true })
      y++
    }
    for (const item of g.items) {
      commandRow({ x: r.x, y, columns: r.columns, rows: 1 }, item, item.value === hi)
      y++
    }
  })
}

/** One command: the quiet highlight fill, faded when disabled, the spinner when it runs. */
export function commandRow(r: Rect, item: CommandItem, highlighted: boolean) {
  const p = K.p
  const bg = highlighted && !item.disabled ? p.highlight : p.background
  fill(r, bg)
  const at = put(r.x + 1, r.y, truncate(item.label, r.columns - 2), {
    fg: item.disabled ? faded(p.foreground, p.background) : p.foreground,
    bg,
  })
  if (item.pending) put(at + 1, r.y, spinner(), { fg: p.foreground, bg })
}

export function command(frame: Frame, rect: Rect, props: CommandProps) {
  Command.Root(frame, props, (root) =>
    props.inert ? Command.Still(root, rect) : Command.Control(root, rect),
  )
}
