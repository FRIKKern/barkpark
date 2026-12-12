// empty-state's stage, row for row as parts/empty-state/example.html.
import * as B from '../../src/internal.ts'
import { type DemoRow, type Item, rowWidth } from '../layout.ts'
import { get, set } from '../store.ts'

/** Every press of an action, by its id, so the key check can tell what was pressed. */
export const CLICKS = 'empty-state-clicks'
const press = (id: string) => () => set(CLICKS, [...get<string[]>(CLICKS, []), id])

const view = (props: B.EmptyStateProps): Item => ({
  size: B.emptyStateSize(props, rowWidth()),
  draw: (f, r) => B.emptyState(f, r, props),
})

export function page(): DemoRow[] {
  return [
    {
      label: 'Empty, with its main action',
      items: [
        view({
          id: 'empty-state-none',
          text: 'No add-ons in this view.',
          action: {
            id: 'empty-state-browse',
            label: 'Browse add-ons',
            variant: 'primary',
            onPress: press('empty-state-browse'),
          },
        }),
      ],
    },
    {
      label: 'Loading, with no action',
      items: [view({ id: 'empty-state-loading', text: 'Loading add-ons', state: 'loading' })],
    },
    {
      label: 'Error: a dashed edge as well as its colour, and an action',
      items: [
        view({
          id: 'empty-state-error',
          text: 'The add-on list could not load.',
          state: 'error',
          action: {
            id: 'empty-state-retry',
            label: 'Try again',
            onPress: press('empty-state-retry'),
          },
        }),
      ],
    },
  ]
}
