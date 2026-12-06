// dialog: opens a task over the page and holds focus there until it closes (parts/dialog): by
// Escape, by its close button, or by an answer, with focus back on the trigger. While it is open,
// Tab moves only between its own buttons and no key reaches the page behind it (tui's trap). The box
// takes the text field's --ui-input edge, UI SDK's radius (light arcs) and its shadow.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, wrap } from 'tui'
import { type Common, isEscape, K } from '../common.ts'
import { fill, panel, put, shadow } from '../paint.ts'
import { button, buttonSize } from './button.ts'

export interface DialogProps extends Common {
  title: string
  description: string
  /** The answers, right-aligned, each closing the dialog. */
  actions: readonly { id: string; label: string; onPress?: () => void }[]
  /** The trigger's focus id, where focus goes back when the dialog closes. */
  returnTo: string
  open: boolean
  onOpenChange: (open: boolean) => void
}

export function dialogRect(screen: Rect, description: string): Rect {
  const columns = Math.min(56, screen.columns - 4)
  const lines = wrap(description, columns - 6).length
  const rows = Math.min(screen.rows - 2, 1 + 1 + 1 + 1 + lines + 1 + 3 + 1 + 1)
  return {
    x: screen.x + Math.floor((screen.columns - columns) / 2),
    y: screen.y + Math.floor((screen.rows - rows) / 2),
    columns,
    rows,
  }
}

export const Dialog = definePrimitive({
  name: 'dialog',
  state: (_c: PrimitiveContext<DialogProps>) => ({}),
  api: (context) => ({
    close() {
      const props = context.props()
      props.onOpenChange(false)
      K.frame.focused = props.returnTo
      context.redraw()
    },
  }),
  agent: (root) => ({
    state: { open: root.props.open, title: root.props.title },
    items: [],
    actions: { close: () => (root.api.close(), '') },
  }),
  slots: (slot, Root) => {
    const Content = slot('content', {
      trap: true,
      present: (part) => part.props.open,
      keys: (key, part) => {
        if (isEscape(key)) return (part.api.close(), true)
        return false
      },
      draw: (part) => {
        const p = K.p
        const r = part.rect
        const props = part.props
        shadow(r)
        panel(r, p.input, p.background)
        const x = r.x + 3
        const w = r.columns - 6
        put(x, r.y + 2, props.title, { fg: p.foreground, bg: p.background, bold: true })
        const lines = wrap(props.description, w)
        lines.forEach((l, i) => put(x, r.y + 4 + i, l, { fg: p.mutedForeground, bg: p.background }))
        // The answers, right-aligned, in a row under the words.
        const ay = r.y + 5 + lines.length
        // Placed from the right, drawn left to right, so Tab meets them in reading order.
        const sizes = props.actions.map((a) => buttonSize({ id: a.id, label: a.label }).columns)
        let ax = r.x + r.columns - 3 - sizes.reduce((n, w) => n + w + 1, -1)
        props.actions.forEach((a, i) => {
          button(
            part.frame,
            { x: ax, y: ay, columns: sizes[i], rows: 3 },
            {
              id: a.id,
              label: a.label,
              onPress: () => {
                a.onPress?.()
                part.api.close()
              },
            },
          )
          ax += sizes[i] + 1
        })
        // The close button in the corner (data-dialog-corner).
        button(
          part.frame,
          { x: r.x + r.columns - 7, y: r.y + 1, columns: 5, rows: 3 },
          {
            id: `${part.core.id}-close`,
            label: '',
            icon: '✕',
            name: 'Close',
            onPress: () => part.api.close(),
          },
        )
        void fill
      },
    })
    return { Root, Content }
  },
})

/** Draws the dialog over everything when open: call from a layer, after the page. */
export function dialog(frame: Frame, props: DialogProps) {
  Dialog.Root(frame, props, (root) => {
    if (!props.open) return
    Dialog.Content(root, dialogRect(frame.rect, props.description))
  })
}
