// What every TUI part shares: the props BarkUI's parts share (disabled, invalid, read-only, and the
// showroom's data-pin), how a state is read (pinned, or live from focus, pointer and keys), and the
// key names, checked against Key.base (Space arrives as name "char" with base "space").
import type { Key, Rect, RootProps } from 'tui'
import { flash, flashing, hovered, K, place } from './paint.ts'

export interface Common extends RootProps {
  id: string
  /** The showroom's data-pin: "hover", "active", "focus-visible", space-separated. Pins a state for viewing. */
  pin?: string
  /** A pinned row is inert: drawn, never focused, never pressed. */
  inert?: boolean
  disabled?: boolean
  invalid?: boolean
  readOnly?: boolean
}

export interface Live {
  focus: boolean
  hover: boolean
  active: boolean
}

/** A part's state now: its pins, or its focus, the pointer over it, and a press just made. */
export function liveState(props: Common, focused: boolean, rect: Rect, focusId: string): Live {
  const pins = (props.pin ?? '').split(/\s+/)
  if (props.inert) {
    return {
      focus: pins.includes('focus-visible'),
      hover: pins.includes('hover'),
      active: pins.includes('active'),
    }
  }
  if (focused) place(focusId, rect)
  return {
    focus: focused || pins.includes('focus-visible'),
    hover: pins.includes('hover') || hovered(rect),
    active: pins.includes('active') || flashing(focusId),
  }
}

export const isEnter = (key: Key) => key.name === 'enter' && !key.ctrl && !key.alt
export const isSpace = (key: Key) =>
  key.name === 'char' && key.base === 'space' && !key.ctrl && !key.alt
export const isEscape = (key: Key) => key.name === 'escape'
export const isClick = (key: Key) => key.mouse?.action === 'press' && key.mouse.button === 'left'
/** A printable character typed on its own (not Space, which BarkUI's lists keep for picking). */
export const typed = (key: Key) =>
  key.name === 'char' && !key.ctrl && !key.alt && key.text.length > 0

export { flash, K }

/** The size a part takes on a stage, in cells. */
export interface Size {
  columns: number
  rows: number
}

/** The ring outside a non-knit part needs a cell all round it; a stage keeps that margin. */
export const RING_MARGIN = 1
