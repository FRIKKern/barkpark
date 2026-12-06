// checkbox's stage, row for row as parts/checkbox/example.html.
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

function live(
  id: string,
  label: string,
  initial: B.CheckState,
  extra: Partial<B.CheckboxProps> = {},
): Item {
  const props: B.CheckboxProps = {
    id,
    label,
    checked: get(id, initial),
    onCheckedChange: (v) => set(id, v),
    ...extra,
  }
  return item(B.checkboxSize(props), (f, r) => B.checkbox(f, r, props), RING_MARGIN)
}

function pinned(
  id: string,
  label: string,
  checked: B.CheckState,
  pin: string,
  extra: Partial<B.CheckboxProps> = {},
): Item {
  const props: B.CheckboxProps = { id, label, checked, pin, inert: true, ...extra }
  return item(B.checkboxSize(props), (f, r) => B.checkbox(f, r, props), RING_MARGIN)
}

export function page(): DemoRow[] {
  const consent = get('checkbox-consent', false as B.CheckState)
  const consentProps: B.CheckboxProps = {
    id: 'checkbox-consent',
    label: 'Share my reading list',
    checked: consent,
    invalid: consent === false,
    onCheckedChange: (v) => set('checkbox-consent', v),
  }
  const error = 'Tick this to share the list.'
  const consentSize = B.checkboxSize(consentProps)
  return [
    {
      label: 'Unchecked, checked, mixed',
      items: [
        live('checkbox-updates', 'Product updates', false),
        live('checkbox-terms', 'Accept the terms', true),
        live('checkbox-topics', 'All topics', 'mixed'),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        live('checkbox-twofactor', 'Two-factor sign-in', true, { readOnly: true }),
        live('checkbox-beta', 'Beta features', false, { disabled: true }),
        live('checkbox-alerts', 'Security alerts', true, { disabled: true }),
      ],
    },
    {
      label: 'Invalid',
      items: [
        item(
          { columns: Math.max(consentSize.columns, error.length + 1), rows: 3 },
          (f, r) => {
            B.checkbox(f, { x: r.x, y: r.y, columns: consentSize.columns, rows: 1 }, consentProps)
            // The field's error stays while the box is unchecked; checking it makes the field valid.
            if (consentProps.invalid) B.fieldError(r.x + 1, r.y + 2, error, r.columns)
          },
          RING_MARGIN,
        ),
      ],
    },
    {
      label: 'Unchecked: hover, pressed, focus',
      items: [
        pinned('checkbox-box-hover', 'Hover', false, 'hover'),
        pinned('checkbox-box-pressed', 'Pressed', false, 'hover active'),
        pinned('checkbox-box-focus', 'Focus', false, 'focus-visible'),
      ],
    },
    {
      label: 'Checked: hover, pressed, focus',
      items: [
        pinned('checkbox-on-hover', 'Hover', true, 'hover'),
        pinned('checkbox-on-pressed', 'Pressed', true, 'hover active'),
        pinned('checkbox-on-focus', 'Focus', true, 'focus-visible'),
      ],
    },
    {
      label: 'Mixed: hover, pressed, focus',
      items: [
        pinned('checkbox-mixed-hover', 'Hover', 'mixed', 'hover'),
        pinned('checkbox-mixed-pressed', 'Pressed', 'mixed', 'hover active'),
        pinned('checkbox-mixed-focus', 'Focus', 'mixed', 'focus-visible'),
      ],
    },
    {
      label: 'Invalid: focus, checked, checked with focus',
      items: [
        pinned('checkbox-bad-focus', 'Focus', false, 'focus-visible', { invalid: true }),
        pinned('checkbox-badon-rest', 'Checked', true, '', { invalid: true }),
        pinned('checkbox-badon-focus', 'Checked with focus', true, 'focus-visible', {
          invalid: true,
        }),
      ],
    },
  ]
}
