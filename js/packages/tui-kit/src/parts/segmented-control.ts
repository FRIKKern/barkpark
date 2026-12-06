// segmented-control: picks one of a few options from a row of items, named by its field, the checked
// one marked by its indicator (parts/segmented-control): the arrow keys move the choice and pass a
// disabled item, with read-only and disabled. One Tab stop. The track is three rows of --ui-muted
// with the knit corner cut; the indicator is a knit box with a --ui-muted-foreground edge, so its
// focus ring is drawn inside it, as base.css draws it on segmented-control-indicator.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import { type Common, flash, isClick, K, liveState, type Size } from '../common.ts'
import { fieldDescription, fieldLabel } from '../field.ts'
import { box, faded, fill, put } from '../paint.ts'

export interface SegmentItem {
  value: string
  label: string
  disabled?: boolean
  /** A pin for this item alone, as the example's inert rows pin one item. */
  pin?: string
}

export interface SegmentedControlProps extends Common {
  label?: string
  description?: string
  items: SegmentItem[]
  value: string
  onValueChange?: (value: string) => void
}

const itemWidth = (i: SegmentItem) => widthOf(i.label) + 6

export function segmentedControlSize(props: SegmentedControlProps): Size {
  const track = props.items.reduce((n, i) => n + itemWidth(i), 0) + 2
  const head = (props.label ? 1 : 0) + (props.description ? 1 : 0)
  return {
    columns: Math.max(track, widthOf(props.label ?? ''), widthOf(props.description ?? '')),
    rows: head + 3,
  }
}

/** The track: three rows of `colour`, its four corner cells cut to a quadrant unless square. */
function track(r: Rect, colour: string) {
  const ground = K.p.background
  fill(r, colour)
  if (K.corner === 'square') return
  const right = r.x + r.columns - 1
  const bottom = r.y + r.rows - 1
  put(r.x, r.y, '▗', { fg: colour, bg: ground })
  put(right, r.y, '▖', { fg: colour, bg: ground })
  put(r.x, bottom, '▝', { fg: colour, bg: ground })
  put(right, bottom, '▘', { fg: colour, bg: ground })
}

export const SegmentedControl = definePrimitive({
  name: 'segmented-control',
  state: (_context: PrimitiveContext<SegmentedControlProps>) => ({ at: '' }),
  api: (context, state) => {
    const enabled = () => context.props().items.filter((i) => !i.disabled)
    const api = {
      current() {
        const at = state.at || context.props().value
        return enabled().some((i) => i.value === at) ? at : (enabled()[0]?.value ?? '')
      },
      move(to: (index: number, count: number) => number, key: Key | null) {
        const props = context.props()
        const list = enabled()
        if (!list.length || props.disabled) return false
        const i = list.findIndex((x) => x.value === api.current())
        state.at = list[Math.max(0, Math.min(list.length - 1, to(i, list.length)))].value
        if (!props.readOnly && state.at !== props.value) props.onValueChange?.(state.at)
        flash(`${context.id}/control`)
        return true
      },
    }
    return api
  },
  agent: (root) => ({
    state: { value: root.props.value, label: root.props.label ?? '' },
    items: root.props.items.map((i) => ({ value: i.value, label: i.label })),
    actions: {
      check: (args) => {
        const it = root.props.items.find((x) => x.value === args[0])
        if (!it || it.disabled || root.props.readOnly || root.props.disabled)
          return `cannot check "${args[0]}"`
        root.props.onValueChange?.(it.value)
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: SegmentedControlProps
      focused: boolean
      core: { id: string }
      api: { current: () => string }
    }) => {
      const props = part.props
      const p = K.p
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      let { x, y } = part.rect
      if (props.label) fieldLabel(x, y++, props.label, { disabled: props.disabled })
      if (props.description) fieldDescription(x, y++, props.description, part.rect.columns)
      const width = props.items.reduce((n, i) => n + itemWidth(i), 0) + 2
      const groundC = props.disabled ? faded(p.muted, p.background) : p.muted
      track({ x, y, columns: width, rows: 3 }, groundC)
      const at = part.api.current()
      let ix = x + 1
      for (const it of props.items) {
        const w = itemWidth(it)
        const pins = (it.pin ?? '').split(/\s+/)
        const checked = it.value === props.value
        const here = it.value === at
        const focus = pins.includes('focus-visible') || (here && s.focus && !props.inert)
        const hover = pins.includes('hover') || (here && s.hover && !props.inert)
        const r = { x: ix, y, columns: w, rows: 3 }
        let fg = checked
          ? p.foreground
          : hover && !props.readOnly && !props.disabled
            ? p.foreground
            : p.mutedForeground
        if (it.disabled || props.disabled) fg = faded(fg, groundC)
        let bg = groundC
        if (checked || focus) {
          // The indicator: a knit box on the track, the track its ground. A focused unchecked item
          // (read-only) takes the ring on its own box.
          const edge = props.disabled ? faded(p.mutedForeground, groundC) : p.mutedForeground
          box(r, {
            fill: checked ? p.background : null,
            edge: checked ? edge : null,
            fg,
            focus,
            ground: groundC,
          })
          bg = checked ? p.background : focus ? groundC : groundC
        }
        put(ix + 3, y + 1, it.label, { fg, bg, bold: checked })
        ix += w
      }
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        if (key.name === 'right' || key.name === 'down')
          return part.api.move((i, n) => (i + 1) % n, key)
        if (key.name === 'left' || key.name === 'up')
          return part.api.move((i, n) => (i - 1 + n) % n, key)
        if (key.name === 'home') return part.api.move(() => 0, key)
        if (key.name === 'end') return part.api.move((_i, n) => n - 1, key)
        return false
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse) return false
        const props = part.props
        let ix = part.rect.x + 1
        for (const it of props.items) {
          const w = itemWidth(it)
          if (key.mouse.x >= ix && key.mouse.x < ix + w && !it.disabled && !props.readOnly)
            props.onValueChange?.(it.value)
          ix += w
        }
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function segmentedControl(frame: Frame, rect: Rect, props: SegmentedControlProps) {
  SegmentedControl.Root(frame, props, (root) =>
    props.inert || props.disabled
      ? SegmentedControl.Still(root, rect)
      : SegmentedControl.Control(root, rect),
  )
}
