// status-badge's stage, row for row as parts/status-badge/example.html.
import * as B from '../../src/internal.ts'
import { type DemoRow, type Item, rowWidth } from '../layout.ts'

const badge = (props: B.StatusBadgeProps, room = rowWidth()): Item => ({
  size: B.statusBadgeSize(props, room),
  draw: (f, r) => B.statusBadge(f, r, props),
})

/** "Barkifact is [On] for this workspace.": the badge in a line of words keeps the line's height. */
function sentence(): Item {
  const before = 'Barkifact is '
  const after = ' for this workspace.'
  const props: B.StatusBadgeProps = { id: 'status-badge-inline', label: 'On', tone: 'success' }
  const size = B.statusBadgeSize(props)
  return {
    size: { columns: B.widthOf(before) + size.columns + B.widthOf(after), rows: 1 },
    draw: (f, r) => {
      const words = { fg: B.K.p.foreground, bg: B.K.p.background }
      const x = B.put(r.x, r.y, before, words)
      B.statusBadge(f, { x, y: r.y, ...size }, props)
      B.put(x + size.columns, r.y, after, words)
    },
  }
}

export function page(): DemoRow[] {
  return [
    {
      label:
        'The four tones, each its own glyph: success, warning, danger (a dashed edge as well as its colour), off',
      items: [
        badge({ id: 'status-badge-on', label: 'On', tone: 'success' }),
        badge({ id: 'status-badge-setup', label: 'Needs setup', tone: 'warning' }),
        badge({ id: 'status-badge-danger', label: 'Error', tone: 'danger' }),
        badge({ id: 'status-badge-off', label: 'Off', tone: 'off' }),
      ],
    },
    {
      label: 'In a sentence, and long words that wrap at phone width',
      items: [
        sentence(),
        badge({
          id: 'status-badge-long',
          label: 'Waiting for the sandbox host to answer',
          tone: 'warning',
        }),
      ],
    },
  ]
}
