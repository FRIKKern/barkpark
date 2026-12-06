// password-input's stage, row for row as parts/password-input/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

function pw(
  props: Omit<B.PasswordInputProps, 'value' | 'visible'> & { value?: string; visible?: boolean },
): Item {
  const id = props.id
  const value = get(id, props.value ?? '')
  const visible = get(`${id}:visible`, props.visible ?? false)
  const full: B.PasswordInputProps = {
    ...props,
    value,
    visible,
    onValueChange: (v) => set(id, v),
    onVisibleChange: (v) => set(`${id}:visible`, v),
  }
  return { size: B.passwordInputSize(full), draw: (f, r) => B.passwordInput(f, r, full) }
}

export function page(): DemoRow[] {
  const box = (
    id: string,
    value: string,
    pin: string,
    o: { visible?: boolean; invalid?: boolean; readOnly?: boolean; disabled?: boolean } = {},
  ) =>
    pw({ id, value, pin, boxOnly: true, inert: true, width: Math.max(14, value.length + 8), ...o })
  const toggle = (id: string, pin: string, o: { visible?: boolean; disabled?: boolean } = {}) =>
    pw({ id, value: 'x', pin, toggleOnly: true, inert: true, ...o })
  const pins = [
    'hover',
    'hover active',
    'focus-visible',
    'hover focus-visible',
    'active focus-visible',
  ]
  return [
    {
      label: 'Hidden, shown',
      items: [
        pw({
          id: 'password-input-new',
          label: 'Password',
          description: 'Use at least 8 characters.',
        }),
        pw({
          id: 'password-input-wifi',
          label: 'Wi-Fi password',
          value: 'sample-wifi-0000',
          visible: true,
          description: 'Guests read it from here, so it starts shown.',
        }),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        pw({
          id: 'password-input-key',
          label: 'Recovery key',
          value: 'sample-key-0000',
          readOnly: true,
        }),
        pw({
          id: 'password-input-admin',
          label: 'Admin password',
          value: 'not-a-real-one',
          disabled: true,
        }),
      ],
    },
    {
      label: 'Invalid',
      items: [
        pw({
          id: 'password-input-confirm',
          label: 'Confirm password',
          value: 'sample-pass',
          invalid: true,
          error: 'The two passwords do not match.',
        }),
      ],
    },
    {
      label: 'Hidden: hover, focus, hover and focus; empty: focus',
      items: [
        box('pw-h-hover', 'Hover', 'hover'),
        box('pw-h-focus', 'Focus', 'focus-visible'),
        box('pw-h-hf', 'Hover and focus', 'hover focus-visible'),
        box('pw-e-focus', '', 'focus-visible'),
      ],
    },
    {
      label: 'Shown: hover, focus, hover and focus',
      items: [
        box('pw-s-hover', 'Hover', 'hover', { visible: true }),
        box('pw-s-focus', 'Focus', 'focus-visible', { visible: true }),
        box('pw-s-hf', 'Hover and focus', 'hover focus-visible', { visible: true }),
      ],
    },
    {
      label: 'Invalid, hidden and shown: hover, focus',
      items: [
        box('pw-ih-hover', 'Hover', 'hover', { invalid: true }),
        box('pw-ih-focus', 'Focus', 'focus-visible', { invalid: true }),
        box('pw-is-hover', 'Hover', 'hover', { invalid: true, visible: true }),
        box('pw-is-focus', 'Focus', 'focus-visible', { invalid: true, visible: true }),
      ],
    },
    {
      label: 'Read-only, hidden and shown: hover, focus; disabled, hidden and shown: hover',
      items: [
        box('pw-rh-hover', 'Hover', 'hover', { readOnly: true }),
        box('pw-rh-focus', 'Focus', 'focus-visible', { readOnly: true }),
        box('pw-rs-hover', 'Hover', 'hover', { readOnly: true, visible: true }),
        box('pw-rs-focus', 'Focus', 'focus-visible', { readOnly: true, visible: true }),
        box('pw-dh-hover', 'Disabled', 'hover', { disabled: true }),
        box('pw-ds-hover', 'Disabled', 'hover', { disabled: true, visible: true }),
      ],
    },
    {
      label: 'Show button, hidden: hover, pressed, focus, hover with focus, pressed with focus',
      items: pins.map((pin, i) => toggle(`pw-t-h-${i}`, pin)),
    },
    {
      label:
        'Show button, shown: hover, pressed, focus, hover with focus, pressed with focus; disabled, hidden and shown: hover',
      items: [
        ...pins.map((pin, i) => toggle(`pw-t-s-${i}`, pin, { visible: true })),
        toggle('pw-t-dh', 'hover', { disabled: true }),
        toggle('pw-t-ds', 'hover', { disabled: true, visible: true }),
      ],
    },
  ]
}
