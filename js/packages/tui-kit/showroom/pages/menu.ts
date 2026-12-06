// menu's stage, row for row as parts/menu/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const ITEMS: B.MenuItem[] = [
  { value: 'rename', label: 'Rename' },
  { value: 'duplicate', label: 'Duplicate' },
  { value: 'move', label: 'Move', disabled: true },
  { value: 'archive', label: 'Archive' },
]

function trigger(id: string, label: string, pin = '', open = false): Item {
  const props: B.MenuProps = { id, label, items: ITEMS, pin, inert: true, open }
  return { size: B.menuTriggerSize(props), draw: (f, r) => B.menu(f, r, props) }
}

function pinnedItem(
  label: string,
  o: { highlighted?: boolean; disabled?: boolean; focus?: boolean },
): Item {
  return { size: B.menuItemSize(label), margin: 1, draw: (_f, r) => B.drawMenuItem(r, label, o) }
}

export function page(): DemoRow[] {
  const chosen = get('menu-page-chosen', 'Nothing chosen yet')
  const live: B.MenuProps = {
    id: 'menu-page',
    label: 'Page actions',
    items: ITEMS,
    onChoose: (v) => set('menu-page-chosen', `Chose ${v}`),
  }
  return [
    {
      label: 'Trigger: rest, hover, focus, open',
      items: [
        trigger('menu-pin-rest', 'Rest'),
        trigger('menu-pin-hover', 'Hover', 'hover'),
        trigger('menu-pin-focus', 'Focus', 'focus-visible'),
        trigger('menu-pin-open', 'Open', '', true),
      ],
    },
    {
      label: 'Inside the open menu: an item at rest, under the pointer, reached by the keys',
      items: [
        pinnedItem('Rename', {}),
        pinnedItem('Rename', { highlighted: true }),
        pinnedItem('Rename', { highlighted: true, focus: true }),
      ],
    },
    {
      label: 'A disabled item: at rest, under the pointer, reached by the keys',
      items: [
        pinnedItem('Move', { disabled: true }),
        pinnedItem('Move', { disabled: true, highlighted: true }),
        pinnedItem('Move', { disabled: true, highlighted: true, focus: true }),
      ],
    },
    {
      label: 'Opens over the page',
      items: [
        { size: B.menuTriggerSize(live), draw: (f, r) => B.menu(f, r, live) },
        {
          size: { columns: B.widthOf(chosen), rows: 3 },
          draw: (_f, r) =>
            B.put(r.x, r.y + 1, chosen, { fg: B.K.p.foreground, bg: B.K.p.background }),
        },
      ],
    },
  ]
}
