// toolbar's stage, row for row as parts/toolbar/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function bar(props: Omit<B.ToolbarProps, 'pressed' | 'onPressedChange'>, initial: string[]): Item {
  const pressed = props.inert ? initial : get(props.id, initial)
  const full: B.ToolbarProps = {
    ...props,
    pressed,
    onPressedChange: (v, on) =>
      set(props.id, on ? [...pressed, v] : pressed.filter((x) => x !== v)),
  }
  return { size: B.toolbarSize(full), draw: (f, r) => B.toolbar(f, r, full) }
}

/** A pinned row: each control its own inert bar, so a narrow stage wraps them as the web's flex row does. */
function pinned(
  props: Omit<B.ToolbarProps, 'pressed' | 'onPressedChange'>,
  initial: string[],
): Item[] {
  return props.items.map((it) =>
    bar(
      { ...props, id: `${props.id}-${it.value}`, items: [it] },
      initial.includes(it.value) ? [it.value] : [],
    ),
  )
}

export function page(): DemoRow[] {
  return [
    {
      label: 'Format bar: toggles, a separator, buttons, one disabled, and a link',
      items: [
        bar(
          {
            id: 'toolbar-format',
            items: [
              { kind: 'toggle', value: 'bold', label: 'Bold' },
              { kind: 'toggle', value: 'italic', label: 'Italic' },
              { kind: 'toggle', value: 'code', label: 'Code' },
              { kind: 'separator', value: 'sep', label: '' },
              { kind: 'button', value: 'link', label: 'Link' },
              { kind: 'button', value: 'clear', label: 'Clear', disabled: true },
              { kind: 'link', value: 'help', label: 'Help' },
            ],
          },
          ['italic'],
        ),
      ],
    },
    {
      label: 'Disabled toolbar, one toggle on',
      items: [
        bar(
          {
            id: 'toolbar-locked',
            disabled: true,
            items: [
              { kind: 'toggle', value: 'bold', label: 'Bold' },
              { kind: 'toggle', value: 'italic', label: 'Italic' },
            ],
          },
          ['bold'],
        ),
      ],
    },
    {
      label: 'A toggle off: hover, pressed (as hover until it lets go), focus',
      items: [
        ...pinned(
          {
            id: 'toolbar-pin-off',
            inert: true,
            items: [
              { kind: 'toggle', value: 'hover', label: 'Hover', pin: 'hover' },
              { kind: 'toggle', value: 'press', label: 'Pressed', pin: 'hover active' },
              { kind: 'toggle', value: 'focus', label: 'Focus', pin: 'focus-visible' },
            ],
          },
          [],
        ),
      ],
    },
    {
      label: 'A toggle on: hover, pressed (as hover until it lets go), focus',
      items: [
        ...pinned(
          {
            id: 'toolbar-pin-on',
            inert: true,
            items: [
              { kind: 'toggle', value: 'hover', label: 'Hover on', pin: 'hover' },
              { kind: 'toggle', value: 'press', label: 'Pressed on', pin: 'hover active' },
              { kind: 'toggle', value: 'focus', label: 'Focus on', pin: 'focus-visible' },
            ],
          },
          ['hover', 'press', 'focus'],
        ),
      ],
    },
    {
      label: 'A button and a link: hover, pressed (as hover), focus; disabled with focus',
      items: [
        ...pinned(
          {
            id: 'toolbar-pin-misc',
            inert: true,
            items: [
              { kind: 'button', value: 'bh', label: 'Button hover', pin: 'hover' },
              { kind: 'button', value: 'bp', label: 'Button pressed', pin: 'hover active' },
              { kind: 'link', value: 'lh', label: 'Link hover', pin: 'hover' },
              { kind: 'link', value: 'lp', label: 'Link pressed', pin: 'hover active' },
              { kind: 'link', value: 'lf', label: 'Link focus', pin: 'focus-visible' },
              {
                kind: 'button',
                value: 'df',
                label: 'Disabled focus',
                pin: 'focus-visible',
                disabled: true,
              },
            ],
          },
          [],
        ),
      ],
    },
  ]
}
