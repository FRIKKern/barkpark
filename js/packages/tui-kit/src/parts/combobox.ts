// combobox: picks one option from a list that opens over the page from a text box (parts/combobox), by
// Down in the box or the button beside it. Typing narrows the list to the options that hold what is
// typed, with an empty line when nothing matches; the arrows move the highlight while focus stays in the
// box, Enter chooses the highlighted option so the box shows it, and Escape closes the list. The chosen
// option is marked by a dot. A disabled combobox shows its value and is passed over. The box is knit; the
// button beside it keeps UI SDK's round edge (decision 0009), drawn here as light arcs.
import { definePrimitive, type Frame, type Key, type PrimitiveContext, type Rect } from 'tui'
import { type Common, isClick, isEnter, isEscape, K, liveState, type Size } from '../common.ts'
import { drawLine, fieldLabel, fieldWidth, inputLook } from '../field.ts'
import { box, faded, panel, put } from '../paint.ts'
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

export interface ComboboxOption {
  value: string
  label: string
}

export interface ComboboxProps extends Common {
  label?: string
  placeholder?: string
  options: ComboboxOption[]
  /** The chosen option's value. */
  value: string
  onValueChange?: (value: string) => void
  empty?: string
  /** Only the box, as the pinned rows show it; `text` is what it holds. */
  boxOnly?: boolean
  text?: string
  width?: number
}

const BUTTON = 5

export function comboboxSize(props: ComboboxProps): Size {
  const columns = props.width ?? (props.boxOnly ? 18 : fieldWidth() - 6)
  return { columns, rows: (props.label && !props.boxOnly ? 1 : 0) + 3 }
}

interface State {
  cursor: number
  open: boolean
  at: number
  /** What is typed, or null while the box shows the chosen option. */
  text: string | null
}

function labelOf(props: ComboboxProps) {
  return props.options.find((o) => o.value === props.value)?.label ?? ''
}

function shown(props: ComboboxProps, st: State) {
  return props.boxOnly ? (props.text ?? '') : (st.text ?? labelOf(props))
}

function filtered(props: ComboboxProps, st: State) {
  return st.text === null
    ? props.options
    : props.options.filter((o) => tfMatches(o.label, st.text ?? ''))
}

export const Combobox = definePrimitive({
  name: 'combobox',
  state: (_context: PrimitiveContext<ComboboxProps>): State => ({
    cursor: 9999,
    open: false,
    at: -1,
    text: null,
  }),
  api: (context, state) => ({
    open() {
      const props = context.props()
      if (props.readOnly || props.disabled) return false
      state.open = true
      state.at = filtered(props, state).findIndex((o) => o.value === props.value)
      return true
    },
    choose(value: string) {
      const props = context.props()
      props.onValueChange?.(value)
      state.text = null
      state.open = false
      state.at = -1
      state.cursor = (props.options.find((o) => o.value === value)?.label ?? '').length
    },
  }),
  agent: (root) => ({
    state: { value: root.props.value, open: root.state.open, text: shown(root.props, root.state) },
    items: root.props.options,
    actions: {
      choose: (args) => {
        if (!root.props.options.some((o) => o.value === args[0])) return `no option "${args[0]}"`
        root.api.choose(args[0] ?? '')
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    type P = {
      rect: Rect
      props: ComboboxProps
      focused: boolean
      core: { id: string }
      state: State
      api: { open: () => boolean }
    }
    const draw = (part: P) => {
      const props = part.props
      const st = part.state
      const r = part.rect
      const p = K.p
      let y = r.y
      if (props.label && !props.boxOnly)
        fieldLabel(r.x, y++, props.label, { disabled: props.disabled })
      const b = { x: r.x, y, columns: props.boxOnly ? r.columns : r.columns - BUTTON - 1, rows: 3 }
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
      const text = shown(props, st)
      drawLine(
        b,
        row,
        { value: text, cursor: part.focused ? Math.min(st.cursor, text.length) : 0 },
        {
          placeholder: props.placeholder,
          fg: look.fg,
          bg: look.fill ?? p.background,
          focused: part.focused,
          pad: 3,
        },
      )
      if (!props.boxOnly) {
        // The button beside the box: UI SDK's round edge in --ui-input, its chevron in --ui-muted-foreground.
        const t = { x: r.x + r.columns - BUTTON, y, columns: BUTTON, rows: 3 }
        const disabled = !!props.disabled
        panel(
          t,
          disabled ? faded(p.input, p.background) : p.input,
          disabled ? p.muted : p.background,
        )
        put(t.x + 2, y + 1, st.open ? '⌃' : '⌄', {
          fg: disabled ? faded(p.mutedForeground, p.muted) : p.mutedForeground,
          bg: disabled ? p.muted : p.background,
        })
      }
      if (!part.focused) {
        st.open = false
        st.text = null
      }
      if (st.open && tfOnScreen()) {
        const found = filtered(props, st)
        const entries: TfEntry[] = found.length
          ? found.map((o, i) => ({
              kind: 'item',
              label: o.label,
              highlighted: i === st.at,
              selected: o.value === props.value,
            }))
          : [{ kind: 'empty', text: props.empty ?? 'No section matches' }]
        const anchor = { x: r.x, y, columns: r.columns, rows: 3 }
        K.layers.push(() =>
          tfListAt(
            tfPlace(anchor, { columns: r.columns, rows: entries.length + 2 }),
            entries,
            anchor,
          ),
        )
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key: Key, part) => {
        const props = part.props
        const st = part.state
        const found = filtered(props, st)
        if (isEscape(key)) {
          if (!st.open) return false
          st.open = false
          return true
        }
        if (key.name === 'down' || key.name === 'up') {
          if (!st.open) return part.api.open() || true
          const next = tfStep(st.at, found.length, key)
          if (next !== null) st.at = next
          return true
        }
        if (isEnter(key)) {
          if (st.open && st.at >= 0 && found[st.at])
            return (part.api.choose(found[st.at].value), true)
          if (st.open) return ((st.open = false), true)
          return false
        }
        if (props.readOnly) return tfEdit({ value: shown(props, st), readOnly: true }, st, key)
        const now = shown(props, st)
        return tfEdit(
          {
            value: now,
            onValueChange: (v) => {
              st.text = v
              st.open = true
              st.at = -1
            },
          },
          st,
          key,
        )
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        // A press on the button opens or closes the list; a press in the box puts focus there.
        if (key.mouse.x >= part.rect.x + part.rect.columns - BUTTON) {
          if (part.state.open) part.state.open = false
          else part.api.open()
        }
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function combobox(frame: Frame, rect: Rect, props: ComboboxProps) {
  Combobox.Root(frame, props, (root) =>
    props.inert || props.disabled ? Combobox.Still(root, rect) : Combobox.Control(root, rect),
  )
}

export function comboboxListSize(entries: TfEntry[]): Size {
  return tfListSize(entries)
}
export function comboboxList(rect: Rect, entries: TfEntry[]) {
  tfList(rect, entries)
}
