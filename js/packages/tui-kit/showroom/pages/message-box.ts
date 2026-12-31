// message-box's stage, row for row as parts/message-box/example.html.
import * as B from '../../src/internal.ts'
import { type DemoRow, type Item, rowWidth } from '../layout.ts'
import { get, set } from '../store.ts'

/** Every press of an action, by its id, so the key check can tell what was pressed. */
export const CLICKS = 'message-box-clicks'
const press = (id: string) => () => set(CLICKS, [...get<string[]>(CLICKS, []), id])

const note = (props: B.MessageBoxProps): Item => ({
  size: B.messageBoxSize(props, rowWidth()),
  draw: (f, r) => B.messageBox(f, r, props),
})

export function page(): DemoRow[] {
  return [
    {
      label: 'Info and success, with no action',
      items: [
        note({
          id: 'message-box-info',
          tone: 'info',
          title: 'Pages open on this server',
          body: 'Barkifact serves pages from this box. A sandbox host keeps them apart from the Studio, and stays an upgrade.',
        }),
        note({
          id: 'message-box-success',
          tone: 'success',
          title: 'Sheets reader is on',
          body: 'It reads the shared sheet every hour, the first time within a minute.',
        }),
      ],
    },
    {
      label:
        'Warning and danger, each with an action; danger has a dashed edge as well as its colour',
      items: [
        note({
          id: 'message-box-warning',
          tone: 'warning',
          title: 'Webhooks need setup',
          body: 'Add the address to send events to before you turn them on.',
          action: {
            id: 'message-box-warning-action',
            label: 'Open settings',
            onPress: press('message-box-warning-action'),
          },
        }),
        note({
          id: 'message-box-danger',
          tone: 'danger',
          title: 'Barkifact could not start',
          body: 'The page server did not answer in 10 seconds. Nothing was changed.',
          action: {
            id: 'message-box-danger-action',
            label: 'Try again',
            onPress: press('message-box-danger-action'),
          },
        }),
      ],
    },
    {
      label: 'No tone named: drawn as info',
      items: [
        note({
          id: 'message-box-plain',
          title: 'Two readers are waiting',
          body: 'They get the next page when it is published.',
        }),
      ],
    },
  ]
}
