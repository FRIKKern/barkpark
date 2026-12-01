// Throwaway probe: the popover's own steps, with a live autocomplete on the same page that is never opened.
// Real-key steps for the popover. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first;
// the first Tab lands on the Add link trigger (the pinned rows are inert). Inside the open popover the Tab order is
// the Address field, then the Close button; it is not modal, so a Tab past the Close button leaves it and closes it.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Add link trigger, focus-visible, the popover closed',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#autocomplete-probe-popover-link-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is open'
      if (t.getAttribute('aria-expanded') !== 'false') return 'the trigger says it is open'
      return t.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#autocomplete-probe-popover-link-trigger': { role: 'button', name: 'Add link' } },
  },
  {
    name: 'Enter opens the popover over the page, focus on its Address field',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-popover-link-content')
      if (!box.matches(':popover-open')) return 'the popover is not open'
      if (root.querySelector('#autocomplete-probe-popover-link-trigger').getAttribute('aria-expanded') !== 'true') return 'the trigger does not say it is open'
      const field = root.querySelector('#autocomplete-probe-popover-link-address')
      return document.activeElement === field || `focus is on ${h.describe(document.activeElement)}`
    },
    ax: { '#autocomplete-probe-popover-link-content': { role: 'dialog', name: 'Add a link' }, '#autocomplete-probe-popover-link-address': { role: 'textbox', name: 'Address' } },
  },
  {
    name: 'Tab moves from the Address field to the Close button, the popover still open',
    keys: ['Tab'],
    expect: (root, h) => {
      if (!root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is not open'
      const close = root.querySelector('#autocomplete-probe-popover-link-close')
      if (document.activeElement !== close) return `focus is on ${h.describe(document.activeElement)}`
      return close.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#autocomplete-probe-popover-link-close': { role: 'button', name: 'Close' } },
  },
  {
    name: 'Escape closes it, focus back on the trigger',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is still open'
      const t = root.querySelector('#autocomplete-probe-popover-link-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      return t.getAttribute('aria-expanded') === 'false' || 'the trigger says it is open'
    },
  },
  {
    name: 'Space opens it again, focus on its Address field',
    keys: ['Space'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is not open'
      if (root.querySelector('#autocomplete-probe-popover-link-trigger').getAttribute('aria-expanded') !== 'true') return 'the trigger does not say it is open'
      const field = root.querySelector('#autocomplete-probe-popover-link-address')
      return document.activeElement === field || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Tab moves to the Close button again, the popover still open',
    keys: ['Tab'],
    expect: (root, h) => {
      if (!root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is not open'
      const close = root.querySelector('#autocomplete-probe-popover-link-close')
      return document.activeElement === close || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Enter on the Close button closes it, focus back on the trigger',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#autocomplete-probe-popover-link-content').matches(':popover-open')) return 'the popover is still open'
      const t = root.querySelector('#autocomplete-probe-popover-link-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      return t.getAttribute('aria-expanded') === 'false' || 'the trigger says it is open'
    },
  },
]
