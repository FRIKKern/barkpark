// slider: picks a number on a scale with one thumb on a track, named by its field (parts/slider): the
// arrow keys move it one step, Page Up and Page Down a large step, Home and End to its ends, with
// read-only and disabled. A solid rail in --ui-muted, the filled part and the thumb in --ui-primary
// (--ui-muted-foreground when read-only); the thumb's ring is drawn outside, round the thumb.
import {
  definePrimitive,
  type Frame,
  type Key,
  type PrimitiveContext,
  type Rect,
  widthOf,
} from 'tui'
import { type Common, flash, isClick, K, liveState, type Size } from '../common.ts'
import { fieldDescription } from '../field.ts'
import { faded, put, ringAround } from '../paint.ts'

export interface SliderProps extends Common {
  label: string
  description?: string
  value: number
  min?: number
  max?: number
  step?: number
  largeStep?: number
  onValueChange?: (value: number) => void
}

export function sliderSize(props: SliderProps): Size {
  return {
    columns: Math.max(24, widthOf(props.description ?? '')),
    rows: props.description ? 5 : 3,
  }
}

export interface ThumbLook {
  hover?: boolean
  dragging?: boolean
  readOnly?: boolean
  disabled?: boolean
}

function fillColour(s: ThumbLook) {
  return s.readOnly ? K.p.mutedForeground : K.p.primary
}

/** The thumb's colour: --bark-slider-thumb, hover and dragging. */
export function thumbColour(s: ThumbLook) {
  const p = K.p
  if (s.readOnly || s.disabled) return fillColour(s)
  if (s.dragging) return p.primaryPressed
  if (s.hover) return p.primaryHover
  return p.primary
}

/** A track `width` cells wide at (x, y), filled to `fraction`, its thumb on it. Returns the thumb's column. */
export function drawTrack(x: number, y: number, width: number, fraction: number, s: ThumbLook) {
  const p = K.p
  const bg = p.background
  const f = (c: string) => (s.disabled ? faded(c, bg) : c)
  const at = x + Math.round(fraction * (width - 1))
  for (let i = 0; i < width; i++) {
    const cx = x + i
    if (cx === at) continue
    put(cx, y, '━', { fg: f(cx < at ? fillColour(s) : p.muted), bg })
  }
  put(at, y, '●', { fg: f(thumbColour(s)), bg })
  return at
}

export const Slider = definePrimitive({
  name: 'slider',
  state: (_context: PrimitiveContext<SliderProps>) => ({}),
  api: (context) => ({
    stepBy(
      to: (v: number, min: number, max: number, step: number, large: number) => number,
      key: Key | null,
    ) {
      const props = context.props()
      if (props.readOnly || props.disabled || props.inert) return false
      const min = props.min ?? 0
      const max = props.max ?? 100
      const step = props.step ?? 1
      const large = props.largeStep ?? 10
      const next = Math.max(min, Math.min(max, to(props.value, min, max, step, large)))
      if (next !== props.value) props.onValueChange?.(next)
      flash(`${context.id}/control`)
      return true
    },
  }),
  agent: (root) => ({
    state: {
      label: root.props.label,
      value: root.props.value,
      min: root.props.min ?? 0,
      max: root.props.max ?? 100,
    },
    items: [],
    actions: {
      set: (args) => {
        const v = Number(args[0])
        if (Number.isNaN(v) || root.props.readOnly || root.props.disabled)
          return 'not a number, or read-only'
        root.props.onValueChange?.(
          Math.max(root.props.min ?? 0, Math.min(root.props.max ?? 100, v)),
        )
        return ''
      },
    },
  }),
  slots: (slot, Root) => {
    const draw = (part: {
      rect: Rect
      props: SliderProps
      focused: boolean
      core: { id: string }
    }) => {
      const props = part.props
      const p = K.p
      const { x, y, columns } = part.rect
      const s = liveState(props, part.focused, part.rect, `${part.core.id}/control`)
      const min = props.min ?? 0
      const max = props.max ?? 100
      const fg = props.disabled ? faded(p.foreground, p.background) : p.foreground
      put(x, y, props.label, { fg, bg: p.background, bold: true })
      const v = String(props.value)
      put(x + columns - widthOf(v), y, v, { fg, bg: p.background })
      const look = {
        hover: s.hover,
        dragging: s.active,
        readOnly: props.readOnly,
        disabled: props.disabled,
      }
      const at = drawTrack(x, y + 2, columns, (props.value - min) / Math.max(1, max - min), look)
      if (s.focus) ringAround({ x: at, y: y + 2, columns: 1, rows: 1 })
      if (props.description) fieldDescription(x, y + 4, props.description, columns)
    }
    const Control = slot('control', {
      focusable: true,
      keys: (key, part) => {
        const api = part.api
        switch (key.name) {
          case 'right':
          case 'up':
            return api.stepBy((v, _a, _b, step) => v + step, key) || true
          case 'left':
          case 'down':
            return api.stepBy((v, _a, _b, step) => v - step, key) || true
          case 'pageup':
            return api.stepBy((v, _a, _b, _s, large) => v + large, key) || true
          case 'pagedown':
            return api.stepBy((v, _a, _b, _s, large) => v - large, key) || true
          case 'home':
            return api.stepBy((_v, min) => min, key) || true
          case 'end':
            return api.stepBy((_v, _min, max) => max, key) || true
        }
        return false
      },
      mouse: (key, part) => {
        if (!isClick(key) || !key.mouse || key.mouse.y !== part.rect.y + 2) return isClick(key)
        const props = part.props
        const min = props.min ?? 0
        const max = props.max ?? 100
        const fraction = (key.mouse.x - part.rect.x) / Math.max(1, part.rect.columns - 1)
        part.api.stepBy(() => Math.round(min + fraction * (max - min)), key)
        return true
      },
      draw,
    })
    const Still = slot('still', { draw })
    return { Root, Control, Still }
  },
})

export function slider(frame: Frame, rect: Rect, props: SliderProps) {
  Slider.Root(frame, props, (root) =>
    props.inert || props.disabled ? Slider.Still(root, rect) : Slider.Control(root, rect),
  )
}

/** A pinned thumb, as the example's inert rows: its words, then the thumb on a short rail. */
export interface ThumbPinProps extends Common {
  label: string
}

export function thumbPinSize(props: ThumbPinProps): Size {
  return { columns: widthOf(props.label) + 6, rows: 1 }
}

export function thumbPin(_frame: Frame, rect: Rect, props: ThumbPinProps) {
  const p = K.p
  const pins = (props.pin ?? '').split(/\s+/)
  const x = put(rect.x, rect.y, `${props.label} `, { fg: p.foreground, bg: p.background })
  const look = {
    hover: pins.includes('hover'),
    dragging: pins.includes('active'),
    readOnly: props.readOnly,
  }
  const at = drawTrack(x, rect.y, 5, 0.5, look)
  if (pins.includes('focus-visible')) ringAround({ x: at, y: rect.y, columns: 1, rows: 1 })
}
