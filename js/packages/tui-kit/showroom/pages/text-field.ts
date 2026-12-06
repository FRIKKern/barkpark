// text-field's stage, row for row as parts/text-field/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

/** A live field, its value kept in the store. */
export function tf(props: Omit<B.TextFieldProps, 'value'> & { value?: string }, margin = 0): Item {
  const id = props.id
  const value = get(id, props.value ?? '')
  const full: B.TextFieldProps = { ...props, value, onValueChange: (v) => set(id, v) }
  return { size: B.textFieldSize(full), draw: (f, r) => B.textField(f, r, full), margin }
}

export function page(): DemoRow[] {
  const pin = (id: string, value: string, pinned: string, invalid = false): Item =>
    tf({ id, value, pin: pinned, invalid, boxOnly: true, inert: true })
  return [
    {
      label: 'Empty, required, filled',
      items: [
        tf({
          id: 'text-field-title',
          label: 'Title',
          placeholder: 'A short, plain title',
          description: 'Shown on the page and in search.',
        }),
        tf({ id: 'text-field-slug', label: 'Slug', required: true, value: 'spring-reading-list' }),
        tf({ id: 'text-field-summary', label: 'Summary', value: 'Twelve books for spring' }),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        tf({ id: 'text-field-id', label: 'Document id', value: 'post-1042', readOnly: true }),
        tf({ id: 'text-field-owner', label: 'Owner', value: 'Editorial', disabled: true }),
      ],
    },
    {
      label: 'Invalid',
      items: [
        tf({
          id: 'text-field-email',
          label: 'Email',
          value: 'pat@',
          invalid: true,
          error: 'Write the whole address, such as pat@example.com.',
          width: 52,
        }),
      ],
    },
    {
      label: 'Field: rest, hover, focus',
      items: [
        pin('tf-pin-rest', 'Rest', ''),
        pin('tf-pin-hover', 'Hover', 'hover'),
        pin('tf-pin-focus', 'Focus', 'focus-visible'),
      ],
    },
    {
      label: 'Invalid: rest, hover, focus',
      items: [
        pin('tf-pin-bad-rest', 'Rest', '', true),
        pin('tf-pin-bad-hover', 'Hover', 'hover', true),
        pin('tf-pin-bad-focus', 'Focus', 'focus-visible', true),
      ],
    },
  ]
}
