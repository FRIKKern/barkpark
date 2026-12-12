// list-row's stage, row for row as parts/list-row/example.html. Each row is its own item, so a row is
// drawn whole on any screen and the page scrolls to the one that has the focus.
import * as B from '../../src/internal.ts'
import { type DemoRow, type Item, rowWidth } from '../layout.ts'
import { get, set } from '../store.ts'

/** Every press in the list, by its id, so the key check can tell a locked row took none. */
export const CLICKS = 'list-row-clicks'
const press = (id: string) => () => set(CLICKS, [...get<string[]>(CLICKS, []), id])

const GLYPH = { barkifact: '◆', sheets: '↻', webhooks: '▣' }

const row = (props: B.ListRowProps): Item => ({
  size: B.listRowSize(props, rowWidth()),
  draw: (f, r) => B.listRowItem(f, r, props),
})

function installed(
  key: keyof typeof GLYPH,
  title: string,
  line: string,
  meta: string,
  more: Partial<B.ListRowProps> = {},
): Item {
  const id = `list-row-${key}`
  return row({
    id,
    title,
    line,
    meta,
    glyph: GLYPH[key],
    onPress: press(id),
    actions: [
      {
        id: `${id}-settings`,
        label: 'Settings',
        name: `${title} settings`,
        onPress: press(`${id}-settings`),
      },
    ],
    ...more,
  })
}

const pinned = (current: boolean): Item[] =>
  (
    [
      ['Rest', ''],
      ['Hover', 'hover'],
      ['Pressed', 'hover active'],
      ['Focus', 'focus-visible'],
    ] as const
  ).map(([title, pin], i) =>
    row({
      id: `list-row-pin-${current ? 'current' : 'row'}-${i}`,
      title,
      line: 'Pages a seated viewer can open',
      meta: 'v1.4',
      glyph: GLYPH.barkifact,
      current,
      pin,
      inert: true,
    }),
  )

export function page(): DemoRow[] {
  return [
    {
      label: 'Installed add-ons: the current one, another, and one that is locked',
      gap: 1,
      items: [
        installed('barkifact', 'Barkifact', 'Pages a seated viewer can open', 'v1.4', {
          current: true,
        }),
        installed(
          'sheets',
          'Sheets reader',
          'Reads a shared sheet into a dataset every hour',
          'v0.9',
        ),
        installed(
          'webhooks',
          'Webhooks',
          'Needs the sandbox, which this server does not run',
          'locked',
          { disabled: true },
        ),
      ],
    },
    { label: 'A row: rest, hover, pressed, focus', items: pinned(false) },
    { label: 'The current row: rest, hover, pressed, focus', items: pinned(true) },
  ]
}
