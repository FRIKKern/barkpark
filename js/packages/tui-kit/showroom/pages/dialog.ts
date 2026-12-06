// dialog's stage, row for row as parts/dialog/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const btn = (props: B.ButtonProps): Item => ({
  size: B.buttonSize(props),
  draw: (f, r) => B.button(f, r, props),
})

export function page(): DemoRow[] {
  const open = get('dialog-rename-open', false)
  const answered = get('dialog-rename-answer', '')
  const props: B.DialogProps = {
    id: 'dialog-rename',
    title: 'Rename page',
    description: 'The new name shows in the page list and in every link to it.',
    actions: [
      {
        id: 'dialog-rename-cancel',
        label: 'Cancel',
        onPress: () => set('dialog-rename-answer', 'Closed by Cancel'),
      },
      {
        id: 'dialog-rename-save',
        label: 'Rename',
        onPress: () => set('dialog-rename-answer', 'Closed by Rename'),
      },
    ],
    returnTo: 'dialog-rename-trigger/control',
    open,
    onOpenChange: (o) => set('dialog-rename-open', o),
  }
  const live: Item[] = [
    {
      size: B.buttonSize({ id: 'dialog-rename-trigger', label: 'Rename page' }),
      draw: (f, r) => {
        B.button(f, r, {
          id: 'dialog-rename-trigger',
          label: 'Rename page',
          onPress: () => set('dialog-rename-open', true),
        })
        if (get('dialog-rename-open', false)) B.K.layers.push(() => B.dialog(f, props))
      },
    },
  ]
  if (answered)
    live.push({
      size: { columns: B.widthOf(answered), rows: 3 },
      draw: (_f, r) =>
        B.put(r.x, r.y + 1, answered, { fg: B.K.p.mutedForeground, bg: B.K.p.background }),
    })
  return [
    {
      label: 'Trigger: rest, hover, focus',
      items: [
        btn({ id: 'dialog-pin-rest', label: 'Rest', inert: true }),
        btn({ id: 'dialog-pin-hover', label: 'Hover', pin: 'hover', inert: true }),
        btn({ id: 'dialog-pin-focus', label: 'Focus', pin: 'focus-visible', inert: true }),
      ],
    },
    { label: 'Opens over the page', items: live },
    {
      label: 'Inside the open dialog: hover',
      items: [
        btn({ id: 'dialog-pin-cancel', label: 'Cancel', pin: 'hover', inert: true }),
        btn({ id: 'dialog-pin-save', label: 'Rename', pin: 'hover', inert: true }),
        btn({ id: 'dialog-pin-close', label: '', icon: '✕', pin: 'hover', inert: true }),
      ],
    },
  ]
}
