// autocomplete: an editor's link box (parts/autocomplete). Typing opens the page addresses that hold the
// typed text over the page, with an empty line when nothing matches; the arrows move the highlight while
// focus stays in the box, Enter takes the highlighted address into the box, and Escape closes the list
// with the typed text kept, so any address may be written. The box is knit (decision 0009).
import { definePrimitive, type Frame, type Key, type PrimitiveContext, type Rect } from 'tui'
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

export interface AutocompleteProps extends Common {
  label?: string
  placeholder?: string
  value: string
  /** The suggestions' labels. */
  items: string[]
  /** What the empty line says. */
  empty?: string
  onValueChange?: (value: string) => void
  boxOnly?: boolean
  width?: number
}

export function autocompleteSize(props: AutocompleteProps): Size {
  const columns = props.width ?? (props.boxOnly ? 20 : fieldWidth())
  return { columns, rows: (props.label && !props.boxOnly ? 1 : 0) + 3 }
}

interface State {
  cursor: number
  open: boolean
  at: number
}

function matches(props: AutocompleteProps) {
  return props.items.filter((i) => tfMatches(i, props.value))
}

export const Autocomplete = definePrimitive({
  name: 'autocomplete',
  state: (context: PrimitiveContext<AutocompleteProps>): State => ({
    cursor: context.props().value.length,
    open: false,
    at: -1,
  }),
  api: (context, state) => ({
    take(label: string) {
      context.props().onValueChange?.(label)
      state.cursor = label.length
      state.open = false
      state.at = -1
    },
  }),
  agent: (root) => ({
    state: {
      value: root.props.value,
      open: root.state.open,
      highlighted: root.state.at >= 0 ? (matches(root.props)[root.state.at] ?? '') : '',
    },
    items: matches(root.props).map((v) => ({ value: v, label: v })),
    actions: {
      take: (args) => {
        root.api.take(args[0] ?? '')
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    type P = {
      rect: Rect
      props: AutocompleteProps
      focused: boolean
      core: { id: string }
      state: State
    }
    const draw = (part: P) => {
      const props = part.props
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
      drawLine(
        b,
        row,
        {
          value: props.value,
          cursor: part.focused ? Math.min(part.state.cursor, props.value.length) : 0,
        },
        {
          placeholder: props.placeholder,
          fg: look.fg,
          bg: look.fill ?? K.p.background,
          focused: part.focused,
          pad: 3,
        },
      )
      if (!part.focused) part.state.open = false
      if (part.state.open && tfOnScreen()) {
        const found = matches(props)
        const entries: TfEntry[] = found.length
          ? found.map((label, i) => ({ kind: 'item', label, highlighted: i === part.state.at }))
          : [{ kind: 'empty', text: props.empty ?? 'No page matches' }]
        K.layers.push(() =>
          tfListAt(tfPlace(b, { columns: b.columns, rows: entries.length + 2 }), entries, b),
        )
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key: Key, part) => {
        const props = part.props
        const st = part.state
        const found = matches(props)
        if (isEscape(key)) {
          if (!st.open) return false
          st.open = false
          st.at = -1
          return true
        }
        if (key.name === 'down' || key.name === 'up') {
          if (props.readOnly) return true
          if (!st.open) {
            st.open = props.value.length > 0
            return true
          }
          const next = tfStep(st.at, found.length, key)
          if (next !== null) st.at = next
          return true
        }
        if (isEnter(key)) {
          if (st.open && st.at >= 0 && found[st.at]) {
            part.api.take(found[st.at])
            return true
          }
          if (st.open) {
            st.open = false
            return true
          }
          return false
        }
        const before = props.value
        const took = tfEdit(props, st, key)
        if (took && !props.readOnly) {
          // The value the edit wrote reaches props on the next frame; open on what was typed.
          const typedNow =
            key.name === 'char' ||
            key.name === 'paste' ||
            key.name === 'backspace' ||
            key.name === 'delete'
          if (typedNow) {
            const after =
              key.name === 'backspace'
                ? before.slice(0, -1)
                : key.name === 'char'
                  ? before + key.text
                  : before
            st.open = after.length > 0
            st.at = -1
          }
        }
        return took
      },
      mouse: (key) => isClick(key),
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function autocomplete(frame: Frame, rect: Rect, props: AutocompleteProps) {
  Autocomplete.Root(frame, props, (root) =>
    props.inert || props.disabled
      ? Autocomplete.Still(root, rect)
      : Autocomplete.Control(root, rect),
  )
}

/** A list sample, drawn where it stands (the pinned rows), the same list the box opens. */
export function autocompleteListSize(entries: TfEntry[]): Size {
  return tfListSize(entries)
}
export function autocompleteList(rect: Rect, entries: TfEntry[]) {
  tfList(rect, entries)
}
