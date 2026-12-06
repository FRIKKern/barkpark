// popover's stage, row for row as parts/popover/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const base = {
  title: 'Add a link',
  description: 'The selected words link to this address.',
  fieldLabel: 'Address',
  placeholder: 'https://example.com',
  value: { value: '', cursor: 0 },
  onValueChange: () => {},
  onOpenChange: () => {},
}

function pinTrigger(id: string, label: string, pin = '', open = false): Item {
  const props: B.PopoverProps = { ...base, id, label, pin, open, inert: true }
  return { size: B.popoverTriggerSize(props), draw: (f, r) => B.popover(f, r, props) }
}

function pinClose(id: string, pin = ''): Item {
  const props: B.ButtonProps = { id, label: '', icon: '✕', name: 'Close', pin, inert: true }
  return { size: B.popoverCloseSize(), draw: (f, r) => B.button(f, r, props) }
}

export function page(): DemoRow[] {
  const live: B.PopoverProps = {
    ...base,
    id: 'popover-link',
    label: 'Add link',
    value: get('popover-link-address', { value: '', cursor: 0 }),
    onValueChange: (l) => set('popover-link-address', l),
    open: get('popover-link-open', false),
    onOpenChange: (o) => set('popover-link-open', o),
  }
  return [
    {
      label: 'Trigger: rest, hover, pressed, focus, open',
      items: [
        pinTrigger('popover-pin-trigger-rest', 'Rest'),
        pinTrigger('popover-pin-trigger-hover', 'Hover', 'hover'),
        pinTrigger('popover-pin-trigger-pressed', 'Pressed', 'hover active'),
        pinTrigger('popover-pin-trigger-focus', 'Focus', 'focus-visible'),
        pinTrigger('popover-pin-trigger-open', 'Open', '', true),
      ],
    },
    {
      label: 'Inside the open popover, the close button: rest, hover, pressed, focus',
      items: [
        pinClose('popover-pin-close-rest'),
        pinClose('popover-pin-close-hover', 'hover'),
        pinClose('popover-pin-close-pressed', 'hover active'),
        pinClose('popover-pin-close-focus', 'focus-visible'),
      ],
    },
    {
      label: 'Opens under its trigger',
      items: [{ size: B.popoverTriggerSize(live), draw: (f, r) => B.popover(f, r, live) }],
    },
  ]
}
