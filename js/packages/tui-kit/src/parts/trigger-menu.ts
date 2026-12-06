// trigger-menu: an editor's slash menu (parts/trigger-menu). Typing / in the Note opens the block kinds
// over the page at the caret, in two groups, and typing on narrows them, with an empty line when nothing
// matches; the arrows move the highlight, which stops on a disabled kind, where Enter chooses nothing;
// Enter on another kind chooses it and takes the typed / out of the Note, and Escape closes the list with
// the typed text kept, focus staying in the Note throughout. The box takes the textarea's looks.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import { type Common, isClick, isEnter, isEscape, K, liveState, type Size } from '../common.ts'
import { drawLine, fieldLabel, fieldWidth, inputLook } from '../field.ts'
import { box } from '../paint.ts'
import {
  type TfEntry,
  tfEdit,
  tfList,
  tfListAt,
  tfListSize,
  tfMatches,
  tfOnScreen,
  tfPlace,
  tfStep,
} from './text-field.ts'

export interface TriggerGroup {
  label: string
  items: { value: string; label: string; disabled?: boolean }[]
}

export interface TriggerMenuProps extends Common {
  label?: string
  placeholder?: string
  value: string
  groups: TriggerGroup[]
  /** The character that opens the list. */
  trigger?: string
  empty?: string
  onValueChange?: (value: string) => void
  /** A kind was chosen: its value. */
  onSelect?: (value: string, label: string) => void
  boxOnly?: boolean
  width?: number
}

export function triggerMenuSize(props: TriggerMenuProps): Size {
  const columns = props.width ?? (props.boxOnly ? 18 : fieldWidth())
  return { columns, rows: (props.label && !props.boxOnly ? 1 : 0) + 3 }
}

interface State {
  cursor: number
  /** Where the typed trigger is, or -1 while the list is closed. */
  slash: number
  at: number
}

function query(props: TriggerMenuProps, st: State) {
  return st.slash < 0
    ? ''
    : props.value.slice(st.slash + 1, Math.min(st.cursor, props.value.length))
}

/** The groups narrowed to what is typed after the trigger; a group with nothing left is dropped. */
function narrowed(props: TriggerMenuProps, st: State) {
  const q = query(props, st)
  return props.groups
    .map((g) => ({ ...g, items: g.items.filter((i) => tfMatches(i.label, q)) }))
    .filter((g) => g.items.length)
}

export function triggerEntries(groups: TriggerGroup[], at: number, empty: string): TfEntry[] {
  const out: TfEntry[] = []
  let n = 0
  groups.forEach((g, gi) => {
    if (gi > 0) out.push({ kind: 'separator' })
    out.push({ kind: 'label', text: g.label })
    for (const i of g.items)
      out.push({ kind: 'item', label: i.label, disabled: i.disabled, highlighted: n++ === at })
  })
  return out.length ? out : [{ kind: 'empty', text: empty }]
}

export const TriggerMenu = definePrimitive({
  name: 'trigger-menu',
  state: (_context: PrimitiveContext<TriggerMenuProps>): State => ({
    cursor: 9999,
    slash: -1,
    at: 0,
  }),
  api: (context, state) => ({
    choose(value: string) {
      const props = context.props()
      const item = props.groups.flatMap((g) => g.items).find((i) => i.value === value)
      if (!item || item.disabled) return false
      if (state.slash >= 0) {
        const end = Math.min(state.cursor, props.value.length)
        props.onValueChange?.(props.value.slice(0, state.slash) + props.value.slice(end))
        state.cursor = state.slash
      }
      state.slash = -1
      props.onSelect?.(item.value, item.label)
      return true
    },
  }),
  agent: (root) => ({
    state: { value: root.props.value, open: root.state.slash >= 0 },
    items: root.props.groups.flatMap((g) =>
      g.items.map((i) => ({ value: i.value, label: i.label })),
    ),
    actions: {
      choose: (args) => (root.api.choose(args[0] ?? '') ? '' : 'no such kind, or disabled'),
    },
  }),
  slots: (slot, Root) => {
    type P = {
      rect: Rect
      props: TriggerMenuProps
      focused: boolean
      core: { id: string }
      state: State
    }
    const draw = (part: P) => {
      const props = part.props
      const st = part.state
      const r = part.rect
      let y = r.y
      if (props.label && !props.boxOnly)
        fieldLabel(r.x, y++, props.label, { disabled: props.disabled })
      const b = { x: r.x, y, columns: r.columns, rows: 3 }
      const s = liveState(props, part.focused, b, `${part.core.id}/control`)
      if (part.focused) K.typing = true
      const look = inputLook({
        invalid: props.invalid,
        readOnly: props.readOnly,
        disabled: props.disabled,
        hover: s.hover,
        focus: s.focus,
      })
      const row = box(b, look)
      const cursor = part.focused ? Math.min(st.cursor, props.value.length) : 0
      drawLine(
        b,
        row,
        { value: props.value, cursor },
        {
          placeholder: props.placeholder,
          fg: look.fg,
          bg: look.fill ?? K.p.background,
          focused: part.focused,
          pad: 3,
        },
      )
      if (!part.focused) st.slash = -1
      if (st.slash >= 0 && tfOnScreen()) {
        const groups = narrowed(props, st)
        const entries = triggerEntries(groups, st.at, props.empty ?? 'Nothing matches')
        // At the caret: the list's left edge under the typed trigger.
        const caret = b.x + 3 + widthOf(props.value.slice(0, st.slash))
        const size = tfListSize(entries, 20)
        K.layers.push(() => tfListAt(tfPlace(b, size, caret - 1), entries, b))
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key: Key, part) => {
        const props = part.props
        const st = part.state
        const open = st.slash >= 0
        const flat = narrowed(props, st).flatMap((g) => g.items)
        if (open && isEscape(key)) return ((st.slash = -1), true)
        if (open && (key.name === 'down' || key.name === 'up')) {
          const next = tfStep(st.at, flat.length, key)
          if (next !== null) st.at = next
          return true
        }
        if (open && isEnter(key)) {
          const item = flat[st.at]
          if (item && !item.disabled) part.api.choose(item.value)
          return true
        }
        const trigger = props.trigger ?? '/'
        const before = props.value
        const at = Math.min(st.cursor, before.length)
        const took = tfEdit(props, st, key)
        if (!took || props.readOnly) return took
        if (key.name === 'char' && key.text === trigger) {
          st.slash = at
          st.at = 0
        } else if (open) {
          // The list closes once the trigger is gone or the caret moves before it.
          const deleted = key.name === 'backspace' && at - 1 <= st.slash
          if (deleted || st.cursor <= st.slash) st.slash = -1
          else st.at = 0
        }
        return true
      },
      mouse: (key) => isClick(key),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function triggerMenu(frame: Frame, rect: Rect, props: TriggerMenuProps) {
  TriggerMenu.Root(frame, props, (root) =>
    props.inert || props.disabled ? TriggerMenu.Still(root, rect) : TriggerMenu.Control(root, rect),
  )
}

export function triggerMenuListSize(entries: TfEntry[]): Size {
  return tfListSize(entries, 20)
}
export function triggerMenuList(rect: Rect, entries: TfEntry[]) {
  tfList(rect, entries)
}
