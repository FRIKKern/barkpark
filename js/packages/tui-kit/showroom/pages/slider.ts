// slider's stage, row for row as parts/slider/example.html.
import { RING_MARGIN } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function live(
  id: string,
  label: string,
  initial: number,
  extra: Partial<B.SliderProps> = {},
): Item {
  const props: B.SliderProps = {
    id,
    label,
    value: get(id, initial),
    onValueChange: (v) => set(id, v),
    ...extra,
  }
  return { size: B.sliderSize(props), draw: (f, r) => B.slider(f, r, props), margin: RING_MARGIN }
}

function pin(label: string, pinned: string, extra: Partial<B.ThumbPinProps> = {}): Item {
  const props: B.ThumbPinProps = {
    id: `slider-pin-${label}`,
    label,
    pin: pinned,
    inert: true,
    ...extra,
  }
  return {
    size: B.thumbPinSize(props),
    draw: (f, r) => B.thumbPin(f, r, props),
    margin: RING_MARGIN,
  }
}

export function page(): DemoRow[] {
  return [
    {
      label: 'One thumb, at rest',
      items: [live('slider-volume', 'Volume', 40, { description: 'How loud alerts play.' })],
    },
    {
      label: 'Disabled at the lowest, read-only at the highest',
      items: [
        live('slider-brightness', 'Brightness', 0, {
          disabled: true,
          description: 'Managed by your organization.',
        }),
        live('slider-storage', 'Storage', 100, {
          readOnly: true,
          description: 'Set by your plan.',
        }),
      ],
    },
    {
      label: 'Thumb: hover, pressed, focus, hover with focus, pressed with focus',
      items: [
        pin('Hover', 'hover'),
        pin('Pressed', 'hover active'),
        pin('Focus', 'focus-visible'),
        pin('Hover with focus', 'hover focus-visible'),
        pin('Pressed with focus', 'hover active focus-visible'),
      ],
    },
    {
      label: 'Read-only thumb: focus',
      items: [pin('Focus', 'focus-visible', { id: 'slider-pin-readonly-focus', readOnly: true })],
    },
  ]
}
