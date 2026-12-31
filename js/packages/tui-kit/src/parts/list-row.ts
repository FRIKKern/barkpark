// list-row: one item of a list, such as an installed add-on (parts/list-row). The row is on the raised
// surface, whatever the stage under it is. It holds a main button that opens the item (a glyph, the
// title, a second line and its meta) and the row's own actions at the end (the button part's small
// buttons). In a row Tab goes from the main button to its actions, then on to the next row; Enter or
// Space presses the main button. At rest the main button draws no fill and no edge; under the pointer
// it takes --ui-input's edge, pressed --ui-muted's fill. The current row keeps the --ui-muted fill with
// a --ui-ring-border edge, and its title is underlined, since the focus ring hides that edge. A disabled row is
// muted words, its main button and its actions take no focus, and a click on it does nothing. The part
// wires no behaviour of its own: the app that holds the list opens a row and moves `current`.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, widthOf, wrap } from 'tui'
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
import { box, type BoxLook, fill, put } from '../paint.ts'
import { palette } from '../theme.ts'
import { button, buttonSize } from './button.ts'

export interface ListRowAction {
  id: string
  label: string
  /** A contextual label ("Barkifact settings"), drawn and read by agents in place of the short label. */
  name?: string
  onPress?: () => void
}

export interface ListRowProps extends Common {
  title: string
  line?: string
  meta?: string
  glyph?: string
  /** The row the app has open (aria-current="true"). */
  current?: boolean
  onPress?: () => void
  actions?: ListRowAction[]
}

/** At least a cap, two lines and a cap. */
const MAIN_ROWS = 4
/** Below this many columns the actions go under the row, as the web's 600px rule puts them. */
const STACK_BELOW = 44

function actionSizes(props: ListRowProps) {
  return (props.actions ?? []).map((a) =>
    buttonSize({ id: a.id, label: a.name ?? a.label, size: 'sm' }),
  )
}

// Measure and draw from the same lines. A long version moves below the title.
function words(props: ListRowProps, columns: number) {
  const room = Math.max(1, columns - 4 - (props.glyph ? widthOf(props.glyph) + 1 : 0))
  const meta = props.meta ?? ''
  const below = meta && widthOf(props.title) + 1 + widthOf(meta) > room
  const title = wrap(props.title, room)
  const line = [...(below ? wrap(meta, room) : []), ...(props.line ? wrap(props.line, room) : [])]
  return { title, line, meta: below ? '' : meta }
}

function layout(props: ListRowProps, columns: number) {
  const sizes = actionSizes(props)
  const room = Math.max(0, columns - 2)
  for (const size of sizes) size.columns = Math.min(size.columns, room)
  const actionsW = sizes.reduce((w, s) => w + s.columns, 0) + Math.max(0, sizes.length - 1) * 2
  const stacked = sizes.length > 0 && (columns < STACK_BELOW || columns < actionsW + 34)
  // The row's padding is one cell each side: the ring round the main button stays inside the row.
  const mainW = Math.max(8, columns - 2 - (sizes.length && !stacked ? actionsW + 2 : 0))
  const vertical = actionsW > room
  const actionsRows = vertical
    ? sizes.reduce((rows, size) => rows + size.rows, 0)
    : Math.max(0, ...sizes.map((s) => s.rows))
  const { title, line } = words(props, mainW)
  const mainRows = Math.max(MAIN_ROWS, title.length + line.length + 2)
  const rows = stacked ? mainRows + actionsRows : mainRows
  return { sizes, actionsW, stacked, vertical, mainW, mainRows, rows }
}

export function listRowSize(props: ListRowProps, columns: number): Size {
  return { columns, rows: layout(props, columns).rows }
}

/** The main button's look, as part.css sets --bark-list-row-bg and -edge in each state. */
export function listRowLook(
  s: { hover: boolean; active: boolean; focus: boolean },
  props: ListRowProps,
): BoxLook {
  const p = K.p
  if (props.disabled)
    return {
      fill: props.current ? p.muted : null,
      edge: props.current ? p.ringBorder : null,
      fg: p.mutedForeground,
    }
  const fillC = props.current || s.active ? p.muted : null
  const edge = props.current ? p.ringBorder : s.hover ? p.input : null
  return { fill: fillC, edge, fg: p.foreground, focus: s.focus }
}

export const ListRow = definePrimitive({
  name: 'list-row',
  state: (_c: PrimitiveContext<ListRowProps>) => ({}),
  api: (context) => ({
    press() {
      const props = context.props()
      if (props.disabled || props.inert) return false
      flash(`${context.id}/control`)
      props.onPress?.()
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.title,
      line: root.props.line ?? '',
      meta: root.props.meta ?? '',
      current: !!root.props.current,
      disabled: !!root.props.disabled,
    },
    items: [],
    actions: { press: () => (root.api.press() ? '' : 'disabled') },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: ListRowProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const r = part.rect
      const p = K.p
      const s = liveState(props, part.focused, r, `${part.core.id}/control`)
      const look = listRowLook(s, props)
      box(r, look)
      const bg = look.fill ?? p.background
      const muted = p.mutedForeground
      const fg = props.disabled ? muted : p.foreground
      const { title, line, meta } = words(props, r.columns)
      const x = r.x + 2
      if (props.glyph) put(x, r.y + 1, props.glyph, { fg, bg })
      const tx = props.glyph ? x + widthOf(props.glyph) + 1 : x
      let y = r.y + 1
      // Focus and hover can draw an edge on any row. Keep a separate mark for current.
      for (const text of title)
        put(tx, y++, text, { fg, bg, bold: !props.disabled, underline: props.current })
      if (meta) put(r.x + r.columns - 2 - widthOf(meta), r.y + 1, meta, { fg: muted, bg })
      for (const text of line) put(tx, y++, text, { fg: muted, bg })
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) =>
        (isEnter(key) || isSpace(key)) && key.alone !== false ? part.api.press() || true : false,
      mouse: (key, part) => (isClick(key) ? part.api.press() || true : false),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/**
 * Draws one row at `rect`: the raised ground, the main button, then its actions. A disabled row
 * disables its actions too, so Tab passes the whole row by.
 */
export function listRowItem(frame: Frame, rect: Rect, props: ListRowProps) {
  const saved = K.p
  // data-surface="raised": every token inside the row reads the raised surface.
  K.p = palette(saved.skin, saved.scheme, 'raised')
  try {
    fill(rect, K.p.background)
    const l = layout(props, rect.columns)
    const main = { x: rect.x + 1, y: rect.y, columns: l.mainW, rows: l.mainRows }
    ListRow.Root(frame, props, (root) =>
      props.inert || props.disabled ? ListRow.Still(root, main) : ListRow.Control(root, main),
    )
    let x = l.stacked ? rect.x + rect.columns - 1 - l.actionsW : main.x + main.columns + 2
    let y = l.stacked ? rect.y + l.mainRows : rect.y
    ;(props.actions ?? []).forEach((a, i) => {
      const size = l.sizes[i]
      if (l.vertical) x = rect.x + rect.columns - 1 - size.columns
      button(
        frame,
        { x, y, ...size },
        {
          id: a.id,
          label: a.name ?? a.label,
          size: 'sm',
          disabled: props.disabled,
          inert: props.inert,
          onPress: a.onPress,
        },
      )
      if (l.vertical) y += size.rows
      else x += size.columns + 2
    })
  } finally {
    K.p = saved
  }
}
