// number-input's stage, row for row as parts/number-input/example.html.
import type { DemoRow, Item } from '../layout.ts'
import * as B from '../../src/internal.ts'
import { get, set } from '../store.ts'

function num(props: Omit<B.NumberInputProps, 'value'> & { value: number }): Item {
  const id = props.id
  const value = get(id, props.value)
  const full: B.NumberInputProps = { ...props, value, onValueChange: (v) => set(id, v) }
  return { size: B.numberInputSize(full), draw: (f, r) => B.numberInput(f, r, full) }
}

export function page(): DemoRow[] {
  const box = (id: string, value: number, pin: string, o: Partial<B.NumberInputProps> = {}) =>
    num({ id, value, min: 0, max: 99, pin, boxOnly: true, inert: true, ...o })
  return [
    {
      label: 'At its lowest, at its highest and invalid',
      items: [
        num({
          id: 'number-input-guests',
          label: 'Guests',
          value: 1,
          min: 1,
          max: 6,
          description: 'A table seats 1 to 6.',
        }),
        num({
          id: 'number-input-nights',
          label: 'Nights',
          value: 14,
          min: 1,
          max: 14,
          invalid: true,
          error: 'The hotel is full on the last of these nights.',
        }),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        num({
          id: 'number-input-seats',
          label: 'Seats included',
          value: 5,
          min: 1,
          max: 20,
          readOnly: true,
        }),
        num({
          id: 'number-input-tickets',
          label: 'Tickets',
          value: 3,
          min: 1,
          max: 10,
          disabled: true,
        }),
      ],
    },
    {
      label: 'Value: hover, focus, hover and focus',
      items: [
        box('ni-p-hover', 2, 'hover'),
        box('ni-p-focus', 3, 'focus-visible'),
        box('ni-p-hf', 4, 'hover focus-visible'),
      ],
    },
    {
      label: 'Invalid: hover, focus, hover and focus',
      items: [
        box('ni-p-ih', 2, 'hover', { invalid: true }),
        box('ni-p-if', 3, 'focus-visible', { invalid: true }),
        box('ni-p-ihf', 4, 'hover focus-visible', { invalid: true }),
      ],
    },
    {
      label: 'Read-only: hover, focus, hover and focus; disabled: hover',
      items: [
        box('ni-p-rh', 5, 'hover', { readOnly: true }),
        box('ni-p-rf', 6, 'focus-visible', { readOnly: true }),
        box('ni-p-rhf', 7, 'hover focus-visible', { readOnly: true }),
        box('ni-p-dh', 8, 'hover', { disabled: true }),
      ],
    },
    {
      label: 'Step buttons: hover on each, hover at a bound',
      items: [
        num({
          id: 'ni-s-less',
          value: 1,
          min: 0,
          max: 9,
          stepOnly: 'less',
          pin: 'hover',
          inert: true,
        }),
        num({
          id: 'ni-s-more',
          value: 1,
          min: 0,
          max: 9,
          stepOnly: 'more',
          pin: 'hover',
          inert: true,
        }),
        num({
          id: 'ni-s-bound',
          value: 9,
          min: 0,
          max: 9,
          stepOnly: 'more',
          pin: 'hover',
          inert: true,
          disabled: true,
        }),
      ],
    },
  ]
}
