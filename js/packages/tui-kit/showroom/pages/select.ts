// select's stage, row for row as parts/select/example.html.
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

const it = (props: B.SelectProps): Item => ({
  size: B.selectSize(props),
  draw: (f, r) => B.select(f, r, props),
})

export function page(): DemoRow[] {
  const status = get('select-status', '')
  const role = get('select-role', 'editor')
  const none: B.MenuItem[] = []
  return [
    {
      label: 'Trigger: rest, focus, open',
      items: [
        it({ id: 'select-pin-rest', items: none, value: '', face: 'Rest', inert: true }),
        it({
          id: 'select-pin-focus',
          items: none,
          value: '',
          face: 'Focus',
          pin: 'focus-visible',
          inert: true,
        }),
        it({
          id: 'select-pin-open',
          items: none,
          value: '',
          face: 'Open',
          open: true,
          inert: true,
        }),
      ],
    },
    {
      label: 'Disabled',
      items: [
        it({
          id: 'select-team',
          label: 'Team',
          items: [{ value: 'design', label: 'Design' }],
          value: 'design',
          disabled: true,
        }),
      ],
    },
    {
      label: 'A placeholder, and chosen',
      items: [
        it({
          id: 'select-status',
          label: 'Status',
          placeholder: 'Pick a status',
          items: [
            { value: 'draft', label: 'Draft' },
            { value: 'live', label: 'Live' },
          ],
          value: status,
          onValueChange: (v) => set('select-status', v),
        }),
        it({
          id: 'select-role',
          label: 'Role',
          items: [
            { value: 'viewer', label: 'Viewer' },
            { value: 'editor', label: 'Editor' },
            { value: 'owner', label: 'Owner', disabled: true },
            { value: 'admin', label: 'Admin' },
          ],
          value: role,
          onValueChange: (v) => set('select-role', v),
        }),
      ],
    },
  ]
}
