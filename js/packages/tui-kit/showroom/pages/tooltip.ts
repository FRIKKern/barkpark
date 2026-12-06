// tooltip's stage, row for row as parts/tooltip/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'

const tip = (props: B.TooltipProps): Item => ({
  size: B.tooltipSize(),
  draw: (f, r) => B.tooltip(f, r, props),
})

export function page(): DemoRow[] {
  const bold = { icon: 'B', iconStyle: 'bold' as const, label: 'Bold' }
  return [
    {
      label: 'Trigger: rest, hover, focus',
      items: [
        tip({ id: 'tooltip-pin-rest', ...bold, inert: true }),
        tip({ id: 'tooltip-pin-hover', ...bold, pin: 'hover', inert: true }),
        tip({ id: 'tooltip-pin-focus', ...bold, pin: 'focus-visible', inert: true }),
      ],
    },
    {
      label:
        'Names each icon button of a format bar, with its key shortcut; a button with its own words has none',
      items: [
        tip({ id: 'tooltip-bold', ...bold, shortcut: 'mod+b' }),
        tip({ id: 'tooltip-italic', icon: 'I', iconStyle: 'italic', label: 'Italic' }),
        {
          size: B.buttonSize({ id: 'tooltip-clear', label: 'Clear formatting' }),
          draw: (f, r) => B.button(f, r, { id: 'tooltip-clear', label: 'Clear formatting' }),
        },
      ],
    },
  ]
}
