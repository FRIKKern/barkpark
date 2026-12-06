// menubar's stage, row for row as parts/menubar/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function pinTrigger(
  label: string,
  s: { hover?: boolean; open?: boolean; disabled?: boolean; focus?: boolean },
): Item {
  return {
    size: { columns: B.widthOf(label) + 4, rows: 1 },
    margin: 1,
    draw: (_f, r) => B.drawMenubarTrigger(r, label, B.menubarTriggerLook(s)),
  }
}

function pinItem(label: string, o: { disabled?: boolean }): Item {
  return {
    size: B.menuItemSize(label),
    margin: 1,
    draw: (_f, r) => B.drawMenuItem(r, label, { highlighted: true, focus: true, ...o }),
  }
}

const MENUS: B.MenubarMenu[] = [
  {
    value: 'file',
    label: 'File',
    items: [
      { value: 'new', label: 'New' },
      { value: 'export', label: 'Export', disabled: true },
    ],
  },
  {
    value: 'edit',
    label: 'Edit',
    items: [
      { value: 'undo', label: 'Undo' },
      { value: 'paste', label: 'Paste' },
    ],
  },
  { value: 'share', label: 'Share', disabled: true, items: [] },
]

export function page(): DemoRow[] {
  const chosen = get('menubar-app-chosen', '')
  const live: B.MenubarProps = {
    id: 'menubar-app',
    label: 'App menus',
    menus: MENUS,
    onChoose: (m, v) => set('menubar-app-chosen', `Chose ${m}: ${v}`),
  }
  const items: Item[] = [
    { size: B.menubarSize(live), margin: 1, draw: (f, r) => B.menubar(f, r, live) },
  ]
  if (chosen)
    items.push({
      size: { columns: B.widthOf(chosen), rows: 1 },
      margin: 1,
      draw: (_f, r) => B.put(r.x, r.y, chosen, { fg: B.K.p.mutedForeground, bg: B.K.p.background }),
    })
  return [
    {
      label: 'Triggers: hover, focus, open, disabled with focus',
      gap: 1,
      items: [
        pinTrigger('Hover', { hover: true }),
        pinTrigger('Focus', { focus: true }),
        pinTrigger('Open', { open: true }),
        pinTrigger('Disabled', { disabled: true, focus: true }),
      ],
    },
    {
      label: 'Items reached by the keys: enabled, disabled',
      items: [pinItem('Archive', {}), pinItem('Delete', { disabled: true })],
    },
    { label: 'App menus', items },
  ]
}
