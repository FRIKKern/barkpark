// textarea's stage, row for row as parts/textarea/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

function ta(props: Omit<B.TextareaProps, 'value'> & { value?: string }): Item {
  const id = props.id
  const value = get(id, props.value ?? '')
  const full: B.TextareaProps = { ...props, value, onValueChange: (v) => set(id, v) }
  return { size: B.textareaSize(full), draw: (f, r) => B.textarea(f, r, full) }
}

export function page(): DemoRow[] {
  const pin = (id: string, value: string, pinned: string, o: Partial<B.TextareaProps> = {}) =>
    ta({ id, value, pin: pinned, boxOnly: true, inert: true, ...o })
  return [
    {
      label: 'Empty, required, filled',
      items: [
        ta({
          id: 'textarea-notes',
          label: 'Notes',
          placeholder: 'Anything the driver should know',
          description: 'Your driver sees these notes.',
        }),
        ta({
          id: 'textarea-message',
          label: 'Message',
          required: true,
          value: 'Thanks for the order.\nIt ships on Monday.',
        }),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        ta({
          id: 'textarea-terms',
          label: 'Terms',
          readOnly: true,
          value: 'Paid within 30 days.\nNo refunds after delivery.',
        }),
        ta({
          id: 'textarea-reply',
          label: 'Reply',
          disabled: true,
          value: 'Replies are closed for this thread.',
        }),
      ],
    },
    {
      label: 'Invalid',
      items: [
        ta({
          id: 'textarea-review',
          label: 'Review',
          invalid: true,
          value: 'Great.',
          error: 'Write at least 20 characters.',
        }),
      ],
    },
    {
      label: 'Filled: hover, focus, hover and focus',
      items: [
        pin('ta-pin-hover', 'Hover', 'hover'),
        pin('ta-pin-focus', 'Focus', 'focus-visible'),
        pin('ta-pin-hf', 'Hover and focus', 'hover focus-visible'),
      ],
    },
    {
      label: 'Empty: hover, focus, hover and focus',
      items: [
        pin('ta-pin-e-hover', '', 'hover', { placeholder: 'Hover' }),
        pin('ta-pin-e-focus', '', 'focus-visible', { placeholder: 'Focus' }),
        pin('ta-pin-e-hf', '', 'hover focus-visible', { placeholder: 'Hover and focus' }),
      ],
    },
    {
      label: 'Invalid: hover, focus, hover and focus',
      items: [
        pin('ta-pin-b-hover', 'Hover', 'hover', { invalid: true }),
        pin('ta-pin-b-focus', 'Focus', 'focus-visible', { invalid: true }),
        pin('ta-pin-b-hf', 'Hover and focus', 'hover focus-visible', { invalid: true }),
      ],
    },
    {
      label: 'Read-only: hover, focus, hover and focus; disabled: hover',
      items: [
        pin('ta-pin-r-hover', 'Read-only hover', 'hover', { readOnly: true }),
        pin('ta-pin-r-focus', 'Read-only focus', 'focus-visible', { readOnly: true }),
        pin('ta-pin-r-hf', 'Read-only hover and focus', 'hover focus-visible', {
          readOnly: true,
          width: 30,
        }),
        pin('ta-pin-d-hover', 'Disabled hover', 'hover', { disabled: true }),
      ],
    },
  ]
}
