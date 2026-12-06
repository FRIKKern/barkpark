// trigger-menu's stage, row for row as parts/trigger-menu/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

const GROUPS: B.TriggerGroup[] = [
  {
    label: 'Text',
    items: [
      { value: 'paragraph', label: 'Paragraph' },
      { value: 'heading', label: 'Heading' },
    ],
  },
  {
    label: 'Media',
    items: [
      { value: 'image', label: 'Image' },
      { value: 'video', label: 'Video', disabled: true },
    ],
  },
]

export function page(): DemoRow[] {
  const pinProps = (
    id: string,
    value: string,
    o: Partial<B.TriggerMenuProps>,
  ): B.TriggerMenuProps => ({ id, value, groups: [], boxOnly: true, inert: true, ...o })
  const pins = [
    pinProps('tm-pin-focus', 'With focus', { pin: 'focus-visible' }),
    pinProps('tm-pin-invalid', 'Invalid', { invalid: true }),
    pinProps('tm-pin-readonly', 'Read-only', { readOnly: true }),
    pinProps('tm-pin-disabled', 'Disabled', { disabled: true }),
  ]
  const none: B.TfEntry[] = [{ kind: 'empty', text: 'No block kind matches' }]
  const noneSize = B.triggerMenuListSize(none)
  // The pinned boxes and the empty list, each its own item: the web stacks them in a column, which here
  // would stand taller than an 80x24 screen, so they wrap along the row instead.
  const pinItems: Item[] = [
    ...pins.map((p): Item => ({
      size: { columns: 18, rows: 3 },
      draw: (f, r) => B.triggerMenu(f, r, p),
    })),
    { size: noneSize, draw: (_f, r) => B.triggerMenuList(r, none) },
  ]
  const list: B.TfEntry[] = [
    { kind: 'label', text: 'Writing' },
    { kind: 'item', label: 'Code block', highlighted: true },
    { kind: 'separator' },
    { kind: 'label', text: 'Embeds' },
    { kind: 'item', label: 'Audio', disabled: true },
    { kind: 'item', label: 'Gallery', disabled: true, highlighted: true },
  ]
  const value = get('trigger-menu-note', '')
  const chosen = get('trigger-menu-chosen', 'No block inserted yet')
  const live: B.TriggerMenuProps = {
    id: 'trigger-menu-note',
    label: 'Note',
    placeholder: 'Type / for a block kind',
    value,
    groups: GROUPS,
    onValueChange: (v) => set('trigger-menu-note', v),
    onSelect: (_v, label) => set('trigger-menu-chosen', `Inserted a ${label} block`),
  }
  const said = String(chosen)
  return [
    {
      label:
        'Text box: focus, invalid, read-only, disabled; no match. List: highlighted, disabled at rest and highlighted',
      items: [
        ...pinItems,
        { size: B.triggerMenuListSize(list), draw: (_f, r) => B.triggerMenuList(r, list) },
      ],
    },
    {
      items: [
        { size: B.triggerMenuSize(live), draw: (f, r) => B.triggerMenu(f, r, live) },
        {
          size: { columns: said.length, rows: 4 },
          draw: (_f, r) =>
            void B.put(r.x, r.y + 2, said, { fg: B.K.p.mutedForeground, bg: B.K.p.background }),
        },
      ],
    },
  ]
}
