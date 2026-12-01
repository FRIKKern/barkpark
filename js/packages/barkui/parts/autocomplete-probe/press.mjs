// Throwaway probe: the popover's steps, then the autocomplete's, on one page. After the popover's last step focus
// is back on its trigger, and the next Tab reaches the Link box (the pinned rows are inert).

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
  {
    name: 'Tab reaches the Link box, focus-visible, empty, the suggestions closed',
    keys: ['Tab'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#autocomplete-probe-link-content')?.matches(':popover-open')) return 'the suggestions are open'
      if (box.value !== '') return `the box holds ${JSON.stringify(box.value)}`
      return box.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#autocomplete-probe-link-input': { role: 'combobox', name: 'Link' } },
  },
  {
    name: 'Typing doc in the Link box opens the suggestions over the page, the three /docs addresses shown and none highlighted, the box holding doc with focus kept in it',
    keys: ['d', 'o', 'c'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      if (box.getAttribute('aria-expanded') !== 'true') return 'the box does not say the suggestions are open'
      const shown = [...list.querySelectorAll('[data-slot="autocomplete-item"]:not([hidden])')].map((e) => e.textContent.trim())
      if (shown.join(' ') !== '/docs/install /docs/links /docs/images') return `shown: ${shown.join(', ') || 'nothing'}`
      const lit = list.querySelectorAll('[data-highlighted]')
      return lit.length === 0 || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ')}`
    },
    ax: { '#autocomplete-probe-link-list': { role: 'listbox' }, '#autocomplete-probe-link-option-docs-install': { role: 'option', name: '/docs/install' } },
  },
  {
    name: 'ArrowDown highlights the first suggestion, /docs/install, the box still holding doc with focus kept in it',
    keys: ['ArrowDown'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      const want = root.querySelector('#autocomplete-probe-link-option-docs-install')
      const lit = list.querySelectorAll('[data-highlighted]')
      if (!(lit.length === 1 && lit[0] === want)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return box.getAttribute('aria-activedescendant') === want.id || `aria-activedescendant is ${box.getAttribute('aria-activedescendant')}`
    },
  },
  {
    name: 'ArrowDown, ArrowDown and ArrowUp move the highlight to /docs/images and back to /docs/links, the box still holding doc',
    keys: ['ArrowDown', 'ArrowDown', 'ArrowUp'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      const want = root.querySelector('#autocomplete-probe-link-option-docs-links')
      const lit = list.querySelectorAll('[data-highlighted]')
      if (!(lit.length === 1 && lit[0] === want)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return box.getAttribute('aria-activedescendant') === want.id || `aria-activedescendant is ${box.getAttribute('aria-activedescendant')}`
    },
  },
  {
    name: 'Enter takes /docs/links into the box: the suggestions close and the box holds /docs/links with focus kept in it',
    keys: ['Enter'],
    wait: 500,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      if (root.querySelector('#autocomplete-probe-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.getAttribute('aria-expanded') !== 'false') return 'the box says the suggestions are open'
      return box.value === '/docs/links' || `the box holds ${JSON.stringify(box.value)}`
    },
  },
  {
    name: 'Five Backspace presses leave /docs/ in the box and open the suggestions again, the three /docs addresses shown and none highlighted',
    keys: ['Backspace', 'Backspace', 'Backspace', 'Backspace', 'Backspace'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (box.value !== '/docs/') return `the box holds ${JSON.stringify(box.value)}`
      const shown = [...list.querySelectorAll('[data-slot="autocomplete-item"]:not([hidden])')].map((e) => e.textContent.trim())
      if (shown.join(' ') !== '/docs/install /docs/links /docs/images') return `shown: ${shown.join(', ') || 'nothing'}`
      const lit = list.querySelectorAll('[data-highlighted]')
      return lit.length === 0 || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ')}`
    },
  },
  {
    name: 'ArrowDown highlights /docs/install, the box still holding /docs/',
    keys: ['ArrowDown'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (box.value !== '/docs/') return `the box holds ${JSON.stringify(box.value)}`
      const lit = list.querySelectorAll('[data-highlighted]')
      return (lit.length === 1 && lit[0] === root.querySelector('#autocomplete-probe-link-option-docs-install')) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'Escape closes the suggestions and keeps the typed /docs/ in the box, not the highlighted /docs/install, focus kept in it',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      if (root.querySelector('#autocomplete-probe-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.getAttribute('aria-expanded') !== 'false') return 'the box says the suggestions are open'
      return box.value === '/docs/' || `the box holds ${JSON.stringify(box.value)}`
    },
  },
  {
    name: 'Typing z opens the suggestions on their empty line, No page matches, no suggestion shown, the box holding /docs/z',
    keys: ['z'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      const list = root.querySelector('#autocomplete-probe-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (box.value !== '/docs/z') return `the box holds ${JSON.stringify(box.value)}`
      const empty = root.querySelector('#autocomplete-probe-link-empty')
      if (!empty?.hasAttribute('data-empty')) return 'the empty line is not marked data-empty'
      if (empty.textContent.trim() !== 'No page matches') return `the empty line says "${empty.textContent.trim()}"`
      const shown = [...list.querySelectorAll('[data-slot="autocomplete-item"]:not([hidden])')]
      return shown.length === 0 || `shown: ${shown.map((e) => h.describe(e)).join(', ')}`
    },
  },
  {
    name: 'Escape closes the empty suggestions and keeps the typed /docs/z in the box, focus kept in it',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-probe-link-input')
      if (root.querySelector('#autocomplete-probe-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      return box.value === '/docs/z' || `the box holds ${JSON.stringify(box.value)}`
    },
  },
]
