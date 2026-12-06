// switch's stage, row for row as parts/switch/example.html.
import { RING_MARGIN } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function live(
  id: string,
  label: string,
  initial: boolean,
  extra: Partial<B.SwitchProps> = {},
): Item {
  const props: B.SwitchProps = {
    id,
    label,
    checked: get(id, initial),
    onCheckedChange: (v) => set(id, v),
    ...extra,
  }
  return {
    size: B.switchSize(props),
    draw: (f, r) => B.switchControl(f, r, props),
    margin: RING_MARGIN,
  }
}

/** A switch in a field: the field's label and description above, its error below. */
function field(
  id: string,
  o: {
    label: string
    description?: string
    error?: string
    initial: boolean
    readOnly?: boolean
    required?: boolean
  },
): Item {
  const checked = get(id, o.initial)
  const invalid = !!o.required && !checked
  const props: B.SwitchProps = {
    id,
    checked,
    readOnly: o.readOnly,
    invalid,
    onCheckedChange: (v) => set(id, v),
  }
  const width = Math.max(
    o.label.length,
    o.description?.length ?? 0,
    o.error?.length ?? 0,
    B.SWITCH_WIDTH + 2,
  )
  const rows = 1 + (o.description ? 1 : 0) + 2 + (o.error ? 2 : 0)
  return {
    size: { columns: width, rows },
    margin: RING_MARGIN,
    draw: (f, r) => {
      let y = r.y
      B.fieldLabel(r.x, y++, o.label)
      if (o.description) B.fieldDescription(r.x, y++, o.description, r.columns)
      y++
      B.switchControl(f, { x: r.x - 1, y, columns: B.SWITCH_WIDTH + 2, rows: 1 }, props)
      if (o.error && invalid) B.fieldError(r.x, y + 2, o.error, r.columns)
    },
  }
}

function pin(
  label: string,
  checked: boolean,
  pinned: string,
  extra: Partial<B.SwitchProps> = {},
): Item {
  const props: B.SwitchProps = {
    id: `switch-pin-${label}-${checked}-${pinned}-${extra.invalid ? 1 : 0}`,
    label,
    checked,
    pin: pinned,
    inert: true,
    ...extra,
  }
  return {
    size: B.switchSize(props),
    draw: (f, r) => B.switchControl(f, r, props),
    margin: RING_MARGIN,
  }
}

const states = (checked: boolean, extra: Partial<B.SwitchProps> = {}) => [
  pin('Rest', checked, '', extra),
  pin('Hover', checked, 'hover', extra),
  pin('Pressed', checked, 'hover active', extra),
  pin('Focus', checked, 'focus-visible', extra),
]

export function page(): DemoRow[] {
  return [
    {
      label: 'Off, on',
      items: [
        live('switch-updates', 'Product updates', false),
        live('switch-alerts', 'Security alerts', true),
      ],
    },
    {
      label: 'Read-only, disabled',
      items: [
        field('switch-backups', {
          label: 'Encrypt backups',
          description: 'Your organization manages this setting.',
          initial: true,
          readOnly: true,
        }),
        live('switch-beta', 'Beta features', false, { disabled: true }),
        live('switch-audit', 'Audit log', true, { disabled: true }),
      ],
    },
    {
      label: 'Required, invalid',
      items: [
        field('switch-two-factor', {
          label: 'Two-factor sign-in',
          error: 'Turn this on to continue.',
          initial: false,
          required: true,
        }),
      ],
    },
    { label: 'Off: rest, hover, pressed, focus', items: states(false) },
    { label: 'On: rest, hover, pressed, focus', items: states(true) },
    { label: 'Invalid: rest, hover, pressed, focus', items: states(false, { invalid: true }) },
    {
      label: 'Invalid and on: rest, hover, pressed, focus',
      items: states(true, { invalid: true }),
    },
    {
      label: 'Read-only and disabled: off, on',
      items: [
        pin('Read-only off', false, '', { readOnly: true }),
        pin('Read-only on', true, '', { readOnly: true }),
        pin('Disabled off', false, '', { disabled: true }),
        pin('Disabled on', true, '', { disabled: true }),
      ],
    },
  ]
}
