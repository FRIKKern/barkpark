// combobox's stage, row for row as parts/combobox/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

const SECTIONS: B.ComboboxOption[] = [
  { value: 'arts', label: 'Arts' },
  { value: 'books', label: 'Books' },
  { value: 'science', label: 'Science' },
  { value: 'travel', label: 'Travel' },
]

function cb(props: Omit<B.ComboboxProps, 'value'> & { value?: string }): Item {
  const id = props.id
  const value = get(id, props.value ?? '')
  const full: B.ComboboxProps = { ...props, value, onValueChange: (v) => set(id, v) }
  return { size: B.comboboxSize(full), draw: (f, r) => B.combobox(f, r, full) }
}

export function page(): DemoRow[] {
  const pin = (id: string, text: string, o: Partial<B.ComboboxProps> = {}) =>
    cb({ id, text, options: [], boxOnly: true, inert: true, ...o })
  const list: B.TfEntry[] = [
    { kind: 'item', label: 'Food', highlighted: true },
    { kind: 'item', label: 'Sport', selected: true },
    { kind: 'item', label: 'Travel', selected: true, highlighted: true },
    { kind: 'empty', text: 'No section matches' },
  ]
  return [
    {
      label: 'Hover, focus, empty, read-only, invalid',
      items: [
        pin('cb-pin-hover', 'Hover', { pin: 'hover' }),
        pin('cb-pin-focus', 'Focus', { pin: 'focus-visible' }),
        pin('cb-pin-empty', '', { placeholder: 'Find a section' }),
        pin('cb-pin-readonly', 'Read-only', { readOnly: true }),
        pin('cb-pin-invalid', 'Invalid', { invalid: true }),
      ],
    },
    {
      items: [
        cb({ id: 'combobox-section', label: 'Section', options: SECTIONS, value: 'books' }),
        cb({
          id: 'combobox-desk',
          label: 'Desk',
          options: [{ value: 'news', label: 'News' }],
          value: 'news',
          disabled: true,
        }),
      ],
    },
    {
      label: 'Open list: highlighted, chosen, both; no match',
      items: [{ size: B.comboboxListSize(list), draw: (_f, r) => B.comboboxList(r, list) }],
    },
  ]
}
