// segmented-control's stage, row for row as parts/segmented-control/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function control(
  props: Omit<B.SegmentedControlProps, 'value' | 'onValueChange'>,
  initial: string,
): Item {
  const full: B.SegmentedControlProps = props.inert
    ? { ...props, value: initial }
    : { ...props, value: get(props.id, initial), onValueChange: (v) => set(props.id, v) }
  return { size: B.segmentedControlSize(full), draw: (f, r) => B.segmentedControl(f, r, full) }
}

export function page(): DemoRow[] {
  return [
    {
      label: 'Choose one, one disabled',
      items: [
        control(
          {
            id: 'segmented-control-range',
            label: 'Range',
            items: [
              { value: 'day', label: 'Day' },
              { value: 'week', label: 'Week' },
              { value: 'month', label: 'Month', disabled: true },
              { value: 'year', label: 'Year' },
            ],
          },
          'day',
        ),
      ],
    },
    {
      label: 'Disabled, read-only',
      items: [
        control(
          {
            id: 'segmented-control-theme',
            label: 'Theme',
            disabled: true,
            items: [
              { value: 'light', label: 'Light' },
              { value: 'dark', label: 'Dark' },
            ],
          },
          'light',
        ),
        control(
          {
            id: 'segmented-control-plan',
            label: 'Your plan',
            description: 'Ask an admin to change plans.',
            readOnly: true,
            items: [
              { value: 'free', label: 'Free' },
              { value: 'pro', label: 'Pro' },
            ],
          },
          'pro',
        ),
      ],
    },
    {
      label: 'Checked with focus, unchecked under the pointer',
      items: [
        control(
          {
            id: 'segmented-control-pin',
            inert: true,
            items: [
              { value: 'focus', label: 'Focus', pin: 'focus-visible' },
              { value: 'hover', label: 'Hover', pin: 'hover' },
            ],
          },
          'focus',
        ),
      ],
    },
    {
      label: 'Read-only with focus: checked, unchecked',
      items: [
        control(
          {
            id: 'segmented-control-pin-ro-a',
            inert: true,
            readOnly: true,
            items: [
              { value: 'checked', label: 'Checked', pin: 'focus-visible' },
              { value: 'rest', label: 'Rest' },
            ],
          },
          'checked',
        ),
        control(
          {
            id: 'segmented-control-pin-ro-b',
            inert: true,
            readOnly: true,
            items: [
              { value: 'on', label: 'On' },
              { value: 'unchecked', label: 'Unchecked', pin: 'focus-visible' },
            ],
          },
          'on',
        ),
      ],
    },
  ]
}
