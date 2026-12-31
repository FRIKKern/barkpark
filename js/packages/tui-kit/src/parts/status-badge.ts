// status-badge: says what state a thing is in, in a few words led by a glyph (parts/status-badge).
// Four tones, each with a glyph of its own shape, so a state never rides on colour alone: success (a
// tick), warning (an open arc), danger (a heavy "!", and a dashed edge as well as its colour) and off (a
// dash). Each tone's words are the sheet's -text colour on its own -soft fill; off is muted words on
// --ui-muted. Not a control: it takes no focus and answers no key.
import { definePrimitive, type Frame, type PrimitiveContext, type Rect, widthOf, wrap } from 'tui'
import { type Common, K, type Size } from '../common.ts'
import { put } from '../paint.ts'

export type BadgeTone = 'success' | 'warning' | 'danger' | 'off'

export interface StatusBadgeProps extends Omit<Common, 'pin' | 'inert' | 'disabled'> {
  label: string
  tone?: BadgeTone
}

/** One glyph per tone, each a shape of its own, as the web's pixel glyphs are. */
export const BADGE_GLYPHS: Record<BadgeTone, string> = {
  success: '✓',
  warning: '◠',
  danger: '!',
  off: '─',
}

/** The ends and the glyph with its space take four cells; the words wrap in what is left. */
const CHROME = 4

export function badgeLook(tone: BadgeTone) {
  const p = K.p
  switch (tone) {
    case 'success':
      return { fill: p.successSoft, fg: p.successText, dashed: false }
    case 'warning':
      return { fill: p.warningSoft, fg: p.warningText, dashed: false }
    case 'danger':
      return { fill: p.dangerSoft, fg: p.dangerText, dashed: true }
    case 'off':
      return { fill: p.muted, fg: p.mutedForeground, dashed: false }
    default:
      throw new Error(`unknown badge tone ${tone}`)
  }
}

/** One row a badge; long words wrap (overflow-wrap: anywhere) inside `room` columns. */
export function statusBadgeSize(props: StatusBadgeProps, room = Infinity): Size {
  const words = widthOf(props.label)
  if (words + CHROME <= room) return { columns: words + CHROME, rows: 1 }
  const lines = wrap(props.label, Math.max(1, room - CHROME))
  return { columns: Math.max(...lines.map(widthOf)) + CHROME, rows: lines.length }
}

export const StatusBadge = definePrimitive({
  name: 'status-badge',
  state: (_c: PrimitiveContext<StatusBadgeProps>) => ({}),
  api: () => ({}),
  agent: (root) => ({
    // The words say the state; the glyph is decoration, as aria-hidden keeps it on the web.
    state: { label: root.props.label, tone: root.props.tone ?? 'off' },
    items: [],
    actions: {},
  }),
  slots: (slot, Root) => {
    const Still = slot('still', {
      draw: (part) => {
        const props = part.props
        const r = part.rect
        const look = badgeLook(props.tone ?? 'off')
        const ground = K.p.background
        const lines =
          r.rows > 1 ? wrap(props.label, Math.max(1, r.columns - CHROME)) : [props.label]
        lines.slice(0, r.rows).forEach((line, i) => {
          const y = r.y + i
          // The ends: half cells of the fill, or the danger tone's dashed edge in its words' colour.
          if (look.dashed) {
            put(r.x, y, '╎', { fg: look.fg, bg: look.fill })
            put(r.x + r.columns - 1, y, '╎', { fg: look.fg, bg: look.fill })
          } else {
            put(r.x, y, '▐', { fg: look.fill, bg: ground })
            put(r.x + r.columns - 1, y, '▌', { fg: look.fill, bg: ground })
          }
          const inner = ' '.repeat(Math.max(0, r.columns - 2))
          put(r.x + 1, y, inner, { fg: look.fg, bg: look.fill })
          if (i === 0)
            put(r.x + 1, y, BADGE_GLYPHS[props.tone ?? 'off'], {
              fg: look.fg,
              bg: look.fill,
              bold: true,
            })
          put(r.x + 3, y, line, { fg: look.fg, bg: look.fill })
        })
      },
    })
    return { Root, Still }
  },
})

/** Draws a badge at `rect`. It is never focusable. */
export function statusBadge(frame: Frame, rect: Rect, props: StatusBadgeProps) {
  StatusBadge.Root(frame, props, (root) => StatusBadge.Still(root, rect))
}
