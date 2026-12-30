// empty-state: what a view shows when it holds nothing (parts/empty-state): a glyph, one short line
// and an optional main action (the button part's), inside a --ui-border edge, in the sheet's muted
// words. Loading turns its open arc in quarter steps and is a status; error is a heavy "!" in
// --bark-danger-text with a dashed edge in the same colour, an alert, its line in --ui-foreground.
// The box takes no focus: Tab passes a state that holds no action, and stops on the action alone.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, widthOf, wrap } from 'tui'
import { type Common, K, type Size } from '../common.ts'
import { panel, put, spinner } from '../paint.ts'
import { button, type ButtonVariant, buttonSize } from './button.ts'

export type EmptyStateKind = 'empty' | 'loading' | 'error'

export interface EmptyStateAction {
  id: string
  label: string
  /** The main action is the solid ink button (primary); "Try again" is the plain one. */
  variant?: ButtonVariant
  onPress?: () => void
}

export interface EmptyStateProps extends Omit<Common, 'pin' | 'inert' | 'readOnly' | 'invalid'> {
  text: string
  state?: EmptyStateKind
  action?: EmptyStateAction
}

/** One glyph per state, each a shape of its own: an empty ring, the turning arc, a heavy "!". */
export const EMPTY_GLYPHS: Record<EmptyStateKind, string> = { empty: '○', loading: '◐', error: '!' }

/** Its line wraps to the box less two cells of edge and four of padding. */
function lines(props: EmptyStateProps, columns: number) {
  return wrap(props.text, Math.max(1, columns - 6))
}

/** Full width: edge, a blank, the glyph, a blank, the line, then a blank and the action when it has one. */
export function emptyStateSize(props: EmptyStateProps, columns: number): Size {
  const action = props.action
    ? buttonSize({ id: props.action.id, label: props.action.label }).rows + 1
    : 0
  return { columns, rows: 2 + 1 + 1 + 1 + lines(props, columns).length + action + 1 }
}

export const EmptyState = definePrimitive({
  name: 'empty-state',
  state: (_c: PrimitiveContext<EmptyStateProps>) => ({}),
  api: () => ({}),
  agent: (root) => {
    const state = root.props.state ?? 'empty'
    return {
      state: {
        text: root.props.text,
        state,
        role: state === 'error' ? 'alert' : state === 'loading' ? 'status' : '',
      },
      items: [],
      actions: {},
    }
  },
  slots: (slot, Root) => {
    const Still = slot('still', {
      draw: (part) => {
        const props = part.props
        const r = part.rect
        const p = K.p
        const state = props.state ?? 'empty'
        const error = state === 'error'
        panel(r, error ? p.dangerText : p.border, p.background, error)
        const mark = error ? p.dangerText : p.mutedForeground
        const fg = error ? p.foreground : p.mutedForeground
        const glyph = state === 'loading' ? spinner() : EMPTY_GLYPHS[state]
        const mid = r.x + Math.floor(r.columns / 2)
        put(mid, r.y + 2, glyph, { fg: mark, bg: p.background, bold: true })
        lines(props, r.columns).forEach((line, i) => {
          const x = r.x + Math.floor((r.columns - widthOf(line)) / 2)
          put(x, r.y + 4 + i, line, { fg, bg: p.background })
        })
      },
    })
    return { Root, Still }
  },
})

/** Draws the empty state at `rect`, then its action, the one thing in it that takes focus. */
export function emptyState(frame: Frame, rect: Rect, props: EmptyStateProps) {
  EmptyState.Root(frame, props, (root) => EmptyState.Still(root, rect))
  const a = props.action
  if (!a) return
  const size = buttonSize({ id: a.id, label: a.label })
  size.columns = Math.min(size.columns, Math.max(0, rect.columns - 4))
  const y = rect.y + 4 + lines(props, rect.columns).length + 1
  const x = rect.x + Math.floor((rect.columns - size.columns) / 2)
  button(
    frame,
    { x, y, ...size },
    { id: a.id, label: a.label, variant: a.variant, disabled: props.disabled, onPress: a.onPress },
  )
}
