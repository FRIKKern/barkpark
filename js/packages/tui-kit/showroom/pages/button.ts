// button's stage, row for row as parts/button/example.html.
import type { Frame, Rect } from 'tui'
import { RING_MARGIN, type Size } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const item = (size: Size, draw: (frame: Frame, rect: Rect) => void, margin = 0): Item => ({
  size,
  draw,
  margin,
})
// ------------------------------------------------------------------------------------------------
// button

function buttonItem(props: B.ButtonProps, margin = RING_MARGIN - 1): Item {
  return item(B.buttonSize(props), (f, r) => B.button(f, r, props), margin)
}

export function page(): DemoRow[] {
  const saving = get('button-save-until', 0) as number
  const pendingNow = saving > 0 && B.K.frame.time < saving
  const pins = (variant: B.ButtonVariant, list: [string, string][]) =>
    list.map(([label, pin], i) =>
      buttonItem({ id: `button-pin-${variant}-${i}`, label, variant, pin, inert: true }),
    )
  return [
    {
      label: 'Variants',
      items: [
        buttonItem({ id: 'button-primary', label: 'Publish', variant: 'primary' }),
        buttonItem({ id: 'button-secondary', label: 'Save draft' }),
        buttonItem({ id: 'button-quiet', label: 'Cancel', variant: 'quiet' }),
        buttonItem({ id: 'button-destructive', label: 'Delete', variant: 'destructive' }),
      ],
    },
    {
      label: 'Disabled',
      items: [
        buttonItem({ id: 'button-disabled', label: 'Unavailable', disabled: true }),
        buttonItem({
          id: 'button-quiet-disabled',
          label: 'Not now',
          variant: 'quiet',
          disabled: true,
        }),
        buttonItem({ id: 'button-after', label: 'Duplicate' }),
      ],
    },
    {
      label: 'Pending',
      items: [
        buttonItem({
          id: 'button-save',
          label: 'Save changes',
          variant: 'primary',
          icon: pendingNow ? undefined : '✓',
          pending: pendingNow,
          onPress: () => set('button-save-until', B.K.frame.time + 2500),
        }),
      ],
    },
    {
      label: 'Sizes',
      items: [
        buttonItem({ id: 'button-sm', label: 'Small', size: 'sm' }),
        buttonItem({ id: 'button-md', label: 'Medium' }),
        buttonItem({ id: 'button-lg', label: 'Large', size: 'lg' }),
        buttonItem({ id: 'button-icon', label: 'New page', icon: '+' }),
        buttonItem({ id: 'button-more', label: '', icon: '⋯', name: 'More' }),
      ],
    },
    {
      label: 'Primary: rest, hover, pressed, focus',
      items: pins('primary', [
        ['Rest', ''],
        ['Hover', 'hover'],
        ['Pressed', 'hover active'],
        ['Focus', 'focus-visible'],
      ]),
    },
    {
      label: 'Secondary: rest, hover, pressed, focus',
      items: pins('secondary', [
        ['Rest', ''],
        ['Hover', 'hover'],
        ['Pressed', 'hover active'],
        ['Focus', 'focus-visible'],
      ]),
    },
    {
      label: 'Quiet and destructive: rest, hover, pressed, focus',
      items: [
        ...pins('quiet', [
          ['Rest', ''],
          ['Hover', 'hover'],
          ['Pressed', 'hover active'],
        ]),
        ...pins('destructive', [
          ['Rest', ''],
          ['Hover', 'hover'],
          ['Pressed', 'hover active'],
          ['Focus', 'focus-visible'],
        ]),
      ],
    },
    {
      label: 'Pending, held',
      items: [
        buttonItem({
          id: 'button-held-primary',
          label: 'Saving',
          variant: 'primary',
          pending: true,
          inert: true,
        }),
        buttonItem({ id: 'button-held-secondary', label: 'Saving', pending: true, inert: true }),
      ],
    },
  ]
}
