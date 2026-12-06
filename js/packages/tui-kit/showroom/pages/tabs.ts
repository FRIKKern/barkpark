// tabs's stage, row for row as parts/tabs/example.html.
import { RING_MARGIN } from '../../src/common.ts'
import * as B from '../../src/internal.ts'
import type { DemoRow, Item } from '../layout.ts'
import { get, set } from '../store.ts'

function live(props: Omit<B.TabsProps, 'value' | 'onValueChange'>, initial: string): Item {
  const full: B.TabsProps = props.inert
    ? { ...props, value: initial }
    : { ...props, value: get(props.id, initial), onValueChange: (v) => set(props.id, v) }
  return { size: B.tabsSize(full), draw: (f, r) => B.tabs(f, r, full), margin: RING_MARGIN }
}

export function page(): DemoRow[] {
  return [
    {
      label: 'Across, one disabled',
      items: [
        live(
          {
            id: 'tabs-main',
            panelWidth: 56,
            items: [
              {
                value: 'overview',
                label: 'Overview',
                panel: 'Revenue, visitors and sign-ups for the last 30 days.',
              },
              {
                value: 'analytics',
                label: 'Analytics',
                panel: 'Where visitors come from and the pages they read most.',
              },
              { value: 'reports', label: 'Reports', panel: 'Monthly reports.', disabled: true },
              {
                value: 'settings',
                label: 'Settings',
                panel: 'Who can see the dashboard, and how often it updates.',
              },
            ],
          },
          'overview',
        ),
      ],
    },
    {
      label: 'Down',
      items: [
        live(
          {
            id: 'tabs-side',
            orientation: 'vertical',
            panelWidth: 36,
            items: [
              { value: 'profile', label: 'Profile', panel: 'Your name and the picture beside it.' },
              { value: 'password', label: 'Password', panel: 'Choose a new password.' },
              { value: 'sessions', label: 'Sessions', panel: 'Where you are signed in now.' },
            ],
          },
          'profile',
        ),
      ],
    },
    {
      label: 'Tab: rest, hover, focus, beside the selected one',
      items: [
        live(
          {
            id: 'tabs-pin-tab',
            inert: true,
            items: [
              { value: 'chosen', label: 'Selected' },
              { value: 'rest', label: 'Rest' },
              { value: 'hover', label: 'Hover', pin: 'hover' },
              { value: 'focus', label: 'Focus', pin: 'focus-visible' },
            ],
          },
          'chosen',
        ),
      ],
    },
    {
      label: 'Selected: hover, focus',
      items: [
        live(
          {
            id: 'tabs-pin-sel-hover',
            inert: true,
            items: [{ value: 'hover', label: 'Hover', pin: 'hover' }],
          },
          'hover',
        ),
        live(
          {
            id: 'tabs-pin-sel-focus',
            inert: true,
            items: [{ value: 'focus', label: 'Focus', pin: 'focus-visible' }],
          },
          'focus',
        ),
      ],
    },
  ]
}
