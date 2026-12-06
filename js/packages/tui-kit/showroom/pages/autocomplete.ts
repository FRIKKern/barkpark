// autocomplete's stage, row for row as parts/autocomplete/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

const PAGES = ['/docs/install', '/docs/links', '/docs/images', '/blog/spring']

function ac(props: Omit<B.AutocompleteProps, 'value' | 'items'> & { value?: string }): Item {
  const id = props.id
  const value = get(id, props.value ?? '')
  const full: B.AutocompleteProps = {
    ...props,
    items: PAGES,
    value,
    onValueChange: (v) => set(id, v),
  }
  return { size: B.autocompleteSize(full), draw: (f, r) => B.autocomplete(f, r, full) }
}

function sample(entries: B.TfEntry[]): Item {
  return { size: B.autocompleteListSize(entries), draw: (_f, r) => B.autocompleteList(r, entries) }
}

export function page(): DemoRow[] {
  const pin = (id: string, value: string, o: Partial<B.AutocompleteProps> = {}) =>
    ac({ id, value, boxOnly: true, inert: true, ...o })
  return [
    {
      label: 'Link box: with text, focus, invalid, invalid with focus, read-only, disabled',
      items: [
        pin('ac-pin-text', '/docs/links'),
        pin('ac-pin-focus', '/docs/', { pin: 'focus-visible' }),
        pin('ac-pin-invalid', 'docs links', { invalid: true }),
        pin('ac-pin-invalid-focus', 'docs/', { invalid: true, pin: 'focus-visible' }),
        pin('ac-pin-readonly', '/docs/install', { readOnly: true }),
        pin('ac-pin-disabled', '/blog/spring', { disabled: true }),
      ],
    },
    {
      label: 'Suggestions: at rest and highlighted; and nothing matches',
      items: [
        sample([
          { kind: 'item', label: '/docs/install' },
          { kind: 'item', label: '/docs/links', highlighted: true },
        ]),
        sample([{ kind: 'empty', text: 'No page matches' }]),
      ],
    },
    { items: [ac({ id: 'autocomplete-link', label: 'Link', placeholder: 'Type a page address' })] },
  ]
}
