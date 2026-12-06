// command's stage, row for row as parts/command/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const GROUPS: B.CommandGroup[] = [
  {
    label: 'Format',
    items: [
      { value: 'bold', label: 'Bold' },
      { value: 'italic', label: 'Italic' },
    ],
  },
  {
    label: 'Insert',
    items: [
      { value: 'link', label: 'Link' },
      { value: 'image', label: 'Image', disabled: true },
      { value: 'table', label: 'Table' },
    ],
  },
]

function sample(id: string, query: string, highlighted: string): Item {
  const props: B.CommandProps = {
    id,
    groups: [
      {
        label: '',
        items: GROUPS.flatMap((g) => g.items).filter(
          (i) => i.value === 'italic' || i.value === 'table',
        ),
      },
    ],
    query: { value: query, cursor: query.length },
    highlighted,
    inert: true,
    columns: 23,
  }
  const rows = B.filterGroups(props.groups, query).reduce((n, g) => n + g.items.length, 0) || 1
  return {
    size: { columns: 23, rows: 2 + 3 + rows },
    draw: (f, r) => {
      // The sample has no group labels: its box and its list.
      B.Command.Root(f, props, (root) => B.Command.Still(root, { ...r, rows: 0 }))
      const p = B.K.p
      B.panel(r, p.input, p.background)
      const box = { x: r.x + 1, y: r.y + 1, columns: r.columns - 2, rows: 3 }
      const row = B.box(box, B.inputLook({}))
      B.drawLine(box, row, props.query, {
        fg: p.foreground,
        bg: p.background,
        focused: false,
        pad: 3,
      })
      B.drawGroups({ x: r.x + 1, y: r.y + 4, columns: r.columns - 2, rows: rows }, props, false)
    },
  }
}

function statesRow(): Item {
  const items: [B.CommandItem, boolean][] = [
    [{ value: 'bold', label: 'Bold' }, false],
    [{ value: 'italic', label: 'Italic' }, true],
    [{ value: 'image', label: 'Image', disabled: true }, false],
    [{ value: 'table', label: 'Table', pending: true }, true],
  ]
  const w = items.reduce((n, [i]) => n + B.widthOf(i.label) + (i.pending ? 4 : 3), 0) + 2
  return {
    size: { columns: Math.max(w, 30), rows: 3 },
    draw: (_f, r) => {
      const p = B.K.p
      B.panel(r, p.input, p.background)
      let x = r.x + 1
      for (const [item, hi] of items) {
        const cw = B.widthOf(item.label) + (item.pending ? 4 : 2)
        B.commandRow({ x, y: r.y + 1, columns: cw, rows: 1 }, item, hi)
        x += cw + 1
      }
    },
  }
}

export function page(): DemoRow[] {
  const ran = get('command-palette-ran', 'No command run yet')
  const live: B.CommandProps = {
    id: 'command-palette',
    groups: GROUPS,
    placeholder: 'Search commands',
    query: get('command-palette-query', { value: '', cursor: 0 }),
    onQueryChange: (l) => set('command-palette-query', l),
    highlighted: get('command-palette-highlighted', ''),
    onHighlight: (v) => set('command-palette-highlighted', v),
    onRun: (_v, label) => set('command-palette-ran', `Ran ${label}`),
  }
  // The palette keeps its full height as it narrows, so the page does not jump while typing.
  const full = B.commandSize({ ...live, query: { value: '', cursor: 0 } })
  return [
    {
      label: 'Filtered by ta; nothing matches taz',
      items: [
        sample('command-pin-filtered', 'ta', 'italic'),
        sample('command-pin-none', 'taz', ''),
      ],
    },
    { label: 'A command at rest, highlighted, disabled, running (pending)', items: [statesRow()] },
    {
      label: 'Type to filter; arrows move, Enter runs',
      items: [
        { size: full, draw: (f, r) => B.command(f, r, live) },
        {
          size: { columns: B.widthOf(ran), rows: 1 },
          draw: (_f, r) => B.put(r.x, r.y, ran, { fg: B.K.p.foreground, bg: B.K.p.background }),
        },
      ],
    },
  ]
}
