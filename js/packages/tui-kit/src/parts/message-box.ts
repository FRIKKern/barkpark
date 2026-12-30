// message-box: a note in a box (parts/message-box): a glyph, a title, a body and an optional action
// at the end (the button part's small button). Info, success, warning and danger, each with a glyph of
// its own shape, on its -soft fill, edged and written in its -text colour; the danger box's edge is dashed
// as well as red. Danger is an alert, the others a status. The box takes no focus: Tab stops on
// its action alone. On a phone the action goes under the words.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, wrap } from 'tui'
import { type Common, K, type Size } from '../common.ts'
import { panel, put } from '../paint.ts'
import { button, buttonSize } from './button.ts'

export type MessageTone = 'info' | 'success' | 'warning' | 'danger'

export interface MessageBoxAction {
  id: string
  label: string
  onPress?: () => void
}

export interface MessageBoxProps extends Omit<Common, 'pin' | 'inert' | 'readOnly' | 'invalid'> {
  title: string
  body?: string
  tone?: MessageTone
  action?: MessageBoxAction
}

/** One glyph per tone, each a shape of its own: an "i", a tick, a triangle, a heavy "!". */
export const MESSAGE_GLYPHS: Record<MessageTone, string> = {
  info: 'i',
  success: '✓',
  warning: '▲',
  danger: '!',
}

export function messageLook(tone: MessageTone) {
  const p = K.p
  switch (tone) {
    case 'info':
      return { fill: p.infoSoft, fg: p.infoText }
    case 'success':
      return { fill: p.successSoft, fg: p.successText }
    case 'warning':
      return { fill: p.warningSoft, fg: p.warningText }
    case 'danger':
      return { fill: p.dangerSoft, fg: p.dangerText }
    default:
      throw new Error(`unknown message tone ${tone}`)
  }
}

/** Below this many columns the action goes under the words, as the web's 600px rule puts it. */
const STACK_BELOW = 56

function layout(props: MessageBoxProps, columns: number) {
  const action = props.action
    ? buttonSize({ id: props.action.id, label: props.action.label, size: 'sm' })
    : null
  const stacked = !!action && (columns < STACK_BELOW || columns < action.columns + 8)
  // Edge, a space, the glyph, a space: the words start at 4; before the far edge a space, or the action and a space.
  const textX = 4
  if (action) action.columns = Math.min(action.columns, Math.max(0, columns - textX - 2))
  const textW = Math.max(1, columns - textX - 2 - (action && !stacked ? action.columns + 1 : 0))
  const title = wrap(props.title, textW)
  const body = props.body ? wrap(props.body, textW) : []
  const words = title.length + body.length
  // Stacked, the action's own half-row cap is the gap under the words.
  const rows = stacked ? 2 + words + (action?.rows ?? 0) : 2 + Math.max(words, action?.rows ?? 0)
  return { action, stacked, textX, textW, title, body, rows }
}

export function messageBoxSize(props: MessageBoxProps, columns: number): Size {
  return { columns, rows: layout(props, columns).rows }
}

export const MessageBox = definePrimitive({
  name: 'message-box',
  state: (_c: PrimitiveContext<MessageBoxProps>) => ({}),
  api: () => ({}),
  agent: (root) => ({
    state: {
      title: root.props.title,
      body: root.props.body ?? '',
      tone: root.props.tone ?? 'info',
      role: root.props.tone === 'danger' ? 'alert' : 'status',
    },
    items: [],
    actions: {},
  }),
  slots: (slot, Root) => {
    const Still = slot('still', {
      draw: (part) => {
        const props = part.props
        const r = part.rect
        const tone = props.tone ?? 'info'
        const look = messageLook(tone)
        const l = layout(props, r.columns)
        panel(r, look.fg, look.fill, tone === 'danger')
        put(r.x + 2, r.y + 1, MESSAGE_GLYPHS[tone], { fg: look.fg, bg: look.fill, bold: true })
        let y = r.y + 1
        for (const line of l.title)
          put(r.x + l.textX, y++, line, { fg: look.fg, bg: look.fill, bold: true })
        for (const line of l.body) put(r.x + l.textX, y++, line, { fg: look.fg, bg: look.fill })
      },
    })
    return { Root, Still }
  },
})

/**
 * Draws the box at `rect`, then its action. The action sits on the box's own fill: its ground is the
 * tone's -soft, as a transparent button shows the box under it on the web.
 */
export function messageBox(frame: Frame, rect: Rect, props: MessageBoxProps) {
  MessageBox.Root(frame, props, (root) => MessageBox.Still(root, rect))
  const a = props.action
  if (!a) return
  const l = layout(props, rect.columns)
  const size = l.action as Size
  const x = l.stacked ? rect.x + l.textX : rect.x + rect.columns - 2 - size.columns
  const y = l.stacked ? rect.y + 1 + l.title.length + l.body.length : rect.y + 1
  const saved = K.p
  K.p = { ...saved, background: messageLook(props.tone ?? 'info').fill }
  try {
    button(
      frame,
      { x, y, ...size },
      { id: a.id, label: a.label, size: 'sm', disabled: props.disabled, onPress: a.onPress },
    )
  } finally {
    K.p = saved
  }
}
