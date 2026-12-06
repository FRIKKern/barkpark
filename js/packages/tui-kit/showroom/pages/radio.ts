// radio's stage, row for row as parts/radio/example.html.
import { RING_MARGIN } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function group(props: Omit<B.RadioGroupProps, 'value' | 'onValueChange'>, initial: string): Item {
  const value = get(props.id, initial)
  const full: B.RadioGroupProps = { ...props, value, onValueChange: (v) => set(props.id, v) }
  if (props.id === 'radio-updates') {
    // Required: invalid, with its error, until a choice is made.
    full.invalid = value === ''
    if (!full.invalid) full.error = undefined
  }
  return {
    size: B.radioGroupSize(full),
    draw: (f, r) => B.radioGroup(f, r, full),
    margin: RING_MARGIN,
  }
}

function pin(
  id: string,
  label: string,
  checked: boolean,
  pinned: string,
  extra: Partial<B.RadioProps> = {},
): Item {
  const props: B.RadioProps = { id, label, checked, pin: pinned, inert: true, ...extra }
  return { size: B.radioSize(props), draw: (f, r) => B.radio(f, r, props), margin: RING_MARGIN }
}

const states = (prefix: string, checked: boolean, extra: Partial<B.RadioProps> = {}) => [
  pin(`${prefix}-rest`, 'Rest', checked, '', extra),
  pin(`${prefix}-hover`, 'Hover', checked, 'hover', extra),
  pin(`${prefix}-pressed`, 'Pressed', checked, 'hover active', extra),
  pin(`${prefix}-focus`, 'Focus', checked, 'focus-visible', extra),
]

export function page(): DemoRow[] {
  return [
    {
      label: 'Choose one, one disabled',
      items: [
        group(
          {
            id: 'radio-speed',
            label: 'Shipping speed',
            options: [
              { value: 'standard', label: 'Standard' },
              { value: 'express', label: 'Express' },
              { value: 'same-day', label: 'Same day', disabled: true },
              { value: 'overnight', label: 'Overnight' },
            ],
          },
          'standard',
        ),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        group(
          {
            id: 'radio-plan',
            label: 'Your plan',
            description: 'Ask an admin to change plans.',
            readOnly: true,
            options: [
              { value: 'free', label: 'Free' },
              { value: 'pro', label: 'Pro' },
            ],
          },
          'pro',
        ),
        group(
          {
            id: 'radio-theme',
            label: 'Theme',
            disabled: true,
            options: [
              { value: 'light', label: 'Light' },
              { value: 'dark', label: 'Dark' },
            ],
          },
          'light',
        ),
      ],
    },
    {
      label: 'Required, invalid',
      items: [
        group(
          {
            id: 'radio-updates',
            label: 'Order updates',
            error: 'Choose how to get order updates.',
            options: [
              { value: 'email', label: 'Email only' },
              { value: 'sms', label: 'SMS only' },
            ],
          },
          '',
        ),
      ],
    },
    { label: 'Unchecked: rest, hover, pressed, focus', items: states('radio-off', false) },
    { label: 'Checked: rest, hover, pressed, focus', items: states('radio-on', true) },
    {
      label: 'Invalid, unchecked: rest, hover, pressed, focus',
      items: states('radio-bad-off', false, { invalid: true }),
    },
    {
      label: 'Invalid, checked: rest, hover, pressed, focus',
      items: states('radio-bad-on', true, { invalid: true }),
    },
    {
      label: 'Read-only, focus: unchecked, checked',
      items: [
        pin('radio-ro-unchecked', 'Unchecked', false, 'focus-visible', { readOnly: true }),
        pin('radio-ro-checked', 'Checked', true, 'focus-visible', { readOnly: true }),
      ],
    },
  ]
}
