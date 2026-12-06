// select: chooses one value from a list that opens over the page (parts/select). The chosen value
// in the trigger, a placeholder until one is chosen, a disabled option the arrows pass over, and a
// disabled select. Enter, Space, Up or Down opens the list at the chosen option; the arrows and a
// typed letter move the highlight, Enter or Space chooses (a dot marks the chosen one), Escape closes.
// The trigger has the text field's height and --ui-input edge; UI SDK turns the edge to
// --ui-ring-border while the list is open.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, truncate } from 'tui'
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
import { fieldLabel, fieldWidth } from '../field.ts'
import { box, type BoxLook, faded, put } from '../paint.ts'
import { drawList, listRect, listWidth, type MenuItem, stepList } from './menu.ts'

export interface SelectProps extends Common {
  /** The field's label, drawn over the trigger; none for a bare pinned trigger. */
  label?: string
  items: readonly MenuItem[]
  /** The chosen value, controlled; "" shows the placeholder. */
  value: string
  placeholder?: string
  onValueChange?: (value: string) => void
  /** Pinned open (data-open). */
  open?: boolean
  /** What a bare pinned trigger shows in place of a value. */
  face?: string
}

interface SelectState {
  open: boolean
  highlighted: number
}

export function selectSize(props: SelectProps): Size {
  return {
    columns: props.label === undefined ? 24 : fieldWidth(),
    rows: props.label === undefined ? 3 : 4,
  }
}

export const Select = definePrimitive({
  name: 'select',
  state: (_c: PrimitiveContext<SelectProps>): SelectState => ({ open: false, highlighted: 0 }),
  api: (context, state) => {
    const items = () => context.props().items
    const chosenIndex = () => items().findIndex((i) => i.value === context.props().value)
    function open() {
      const at = chosenIndex()
      state.open = true
      state.highlighted =
        at >= 0
          ? at
          : Math.max(
              0,
              items().findIndex((i) => !i.disabled),
            )
      context.redraw()
    }
    function close() {
      state.open = false
      context.redraw()
    }
    function choose(at: number) {
      const item = items()[at]
      if (!item || item.disabled) return false
      context.props().onValueChange?.(item.value)
      close()
      return true
    }
    function keys(key: import('tui').Key) {
      const props = context.props()
      if (props.disabled || props.inert) return false
      if (!state.open) {
        if (isEnter(key) || isSpace(key) || key.name === 'down' || key.name === 'up')
          return (open(), true)
        // A letter on the closed trigger chooses the next option it starts, as a native select does.
        if (typed(key) && key.text !== ' ') {
          const next = stepList(items(), chosenIndex(), key, true)
          if (next !== null && next !== chosenIndex()) props.onValueChange?.(items()[next].value)
          return true
        }
        return false
      }
      if (isEscape(key)) return (close(), true)
      if (isEnter(key) || isSpace(key)) return (choose(state.highlighted), true)
      const next = stepList(items(), state.highlighted, key, true)
      if (next !== null) state.highlighted = next
      return true
    }
    return { open, close, choose, keys }
  },
  agent: (root) => ({
    state: { value: root.props.value, open: root.state.open },
    items: root.props.items.map((i) => ({ value: i.value, label: i.label })),
    actions: {
      select: (args) => {
        const at = root.props.items.findIndex((i) => i.value === args[0])
        if (at < 0) return `no option "${args[0]}"`
        return root.api.choose(at) ? '' : `"${args[0]}" is disabled`
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: SelectProps
      focused: boolean
      core: { id: string }
      state: SelectState
    }) => {
      const props = part.props
      const p = K.p
      const bare = props.label === undefined
      const trig: Rect = bare ? part.rect : { ...part.rect, y: part.rect.y + 1, rows: 3 }
      if (!bare)
        fieldLabel(part.rect.x, part.rect.y, props.label as string, { disabled: props.disabled })
      const s = liveState(props, part.focused, trig, `${part.core.id}/control`)
      if (part.state.open && !part.focused) part.state.open = false
      const open = part.state.open || !!props.open
      const disabled = !!props.disabled
      const look: BoxLook = disabled
        ? { fill: p.muted, edge: p.input, fg: p.mutedForeground }
        : {
            fill: null,
            edge: open ? p.ringBorder : p.input,
            fg: p.foreground,
            focus: s.focus && !part.state.open,
          }
      const row = box(trig, look)
      const bg = look.focus ? p.background : (look.fill ?? p.background)
      const chosen = props.items.find((i) => i.value === props.value)
      const words = props.face ?? chosen?.label ?? props.placeholder ?? ''
      const quiet = !props.face && !chosen
      put(trig.x + 3, row, truncate(words, trig.columns - 8), {
        fg: disabled ? p.mutedForeground : quiet ? p.mutedForeground : p.foreground,
        bg,
      })
      put(trig.x + trig.columns - 4, row, open ? '▴' : '▾', {
        fg: disabled ? faded(p.mutedForeground, bg) : p.mutedForeground,
        bg,
      })
      if (part.state.open && K.clip.columns > 0) {
        const items = props.items
        const state = part.state
        const value = props.value
        K.layers.push(() => {
          const r = listRect(trig, listWidth(items, trig.columns), items.length)
          drawList(r, items, {
            highlighted: state.highlighted,
            selected: value,
            above: r.y < trig.y,
          })
        })
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => part.api.keys(key),
      mouse: (key, part) => {
        if (!isClick(key)) return false
        if (part.state.open) part.api.close()
        else part.api.open()
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

/** A disabled select is passed over by Tab, as UI SDK's disabled trigger is. */
export function select(frame: Frame, rect: Rect, props: SelectProps) {
  Select.Root(frame, props, (root) =>
    props.inert || props.disabled ? Select.Still(root, rect) : Select.Control(root, rect),
  )
}
