// toggle's stage, row for row as parts/toggle/example.html.
import { RING_MARGIN } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function toggleItem(props: B.ToggleProps): Item {
  return {
    size: B.toggleSize(props),
    draw: (f, r) => B.toggle(f, r, props),
    margin: RING_MARGIN - 1,
  }
}

function live(id: string, label: string, initial: boolean): Item {
  return toggleItem({ id, label, pressed: get(id, initial), onPressedChange: (v) => set(id, v) })
}

export function page(): DemoRow[] {
  const pins = (pressed: boolean, list: [string, string][]) =>
    list.map(([label, pin], i) =>
      toggleItem({
        id: `toggle-pin-${pressed ? 'on' : 'off'}-${i}`,
        label,
        pressed,
        pin,
        inert: true,
      }),
    )
  return [
    {
      label: 'Off and on',
      items: [live('toggle-follow', 'Follow', false), live('toggle-wrap', 'Wrap lines', true)],
    },
    {
      label: 'Disabled, off and on',
      items: [
        toggleItem({ id: 'toggle-locked-off', label: 'Notify', pressed: false, disabled: true }),
        toggleItem({ id: 'toggle-locked-on', label: 'Pinned', pressed: true, disabled: true }),
        live('toggle-after', 'Show hidden', false),
      ],
    },
    {
      label: 'Off: hover, pressed, focus',
      items: pins(false, [
        ['Hover', 'hover'],
        ['Pressed', 'hover active'],
        ['Focus', 'focus-visible'],
      ]),
    },
    {
      label: 'On: hover, pressed, focus',
      items: pins(true, [
        ['Hover on', 'hover'],
        ['Pressed on', 'hover active'],
        ['Focus on', 'focus-visible'],
      ]),
    },
  ]
}
