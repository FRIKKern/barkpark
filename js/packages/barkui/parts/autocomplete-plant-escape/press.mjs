// Real-key steps for the autocomplete. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the Link box (the pinned rows are inert), which is empty. The suggestions, in order:
// /docs/install, /docs/links, /docs/images, /blog/spring. UI SDK shows those that hold the typed text and highlights
// none until an arrow is pressed. Focus stays in the box throughout: the list is pointed at by aria-controls and the
// highlight by aria-activedescendant, never focused.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Link box, focus-visible, empty, the suggestions closed',
    keys: ['Tab'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#autocomplete-plant-escape-link-content')?.matches(':popover-open')) return 'the suggestions are open'
      if (box.value !== '') return `the box holds ${JSON.stringify(box.value)}`
      return box.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#autocomplete-plant-escape-link-input': { role: 'combobox', name: 'Link' } },
  },
  {
    name: 'Typing doc in the Link box opens the suggestions over the page, the three /docs addresses shown and none highlighted, the box holding doc with focus kept in it',
    keys: ['d', 'o', 'c'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      if (box.getAttribute('aria-expanded') !== 'true') return 'the box does not say the suggestions are open'
      const shown = [...list.querySelectorAll('[data-slot="autocomplete-item"]:not([hidden])')].map((e) => e.textContent.trim())
      if (shown.join(' ') !== '/docs/install /docs/links /docs/images') return `shown: ${shown.join(', ') || 'nothing'}`
      const lit = list.querySelectorAll('[data-highlighted]')
      return lit.length === 0 || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ')}`
    },
    ax: { '#autocomplete-plant-escape-link-list': { role: 'listbox' }, '#autocomplete-plant-escape-link-option-docs-install': { role: 'option', name: '/docs/install' } },
  },
  {
    name: 'ArrowDown highlights the first suggestion, /docs/install, the box still holding doc with focus kept in it',
    keys: ['ArrowDown'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      const want = root.querySelector('#autocomplete-plant-escape-link-option-docs-install')
      const lit = list.querySelectorAll('[data-highlighted]')
      if (!(lit.length === 1 && lit[0] === want)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return box.getAttribute('aria-activedescendant') === want.id || `aria-activedescendant is ${box.getAttribute('aria-activedescendant')}`
    },
  },
  {
    name: 'ArrowDown, ArrowDown and ArrowUp move the highlight to /docs/images and back to /docs/links, the box still holding doc',
    keys: ['ArrowDown', 'ArrowDown', 'ArrowUp'],
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'doc') return `the box holds ${JSON.stringify(box.value)}`
      const want = root.querySelector('#autocomplete-plant-escape-link-option-docs-links')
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
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      if (root.querySelector('#autocomplete-plant-escape-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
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
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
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
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (box.value !== '/docs/') return `the box holds ${JSON.stringify(box.value)}`
      const lit = list.querySelectorAll('[data-highlighted]')
      return (lit.length === 1 && lit[0] === root.querySelector('#autocomplete-plant-escape-link-option-docs-install')) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'Escape closes the suggestions and keeps the typed /docs/ in the box, not the highlighted /docs/install, focus kept in it',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      if (root.querySelector('#autocomplete-plant-escape-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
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
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      const list = root.querySelector('#autocomplete-plant-escape-link-content')
      if (!list?.matches(':popover-open')) return 'the suggestions are not open'
      if (box.value !== '/docs/z') return `the box holds ${JSON.stringify(box.value)}`
      const empty = root.querySelector('#autocomplete-plant-escape-link-empty')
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
      const box = root.querySelector('#autocomplete-plant-escape-link-input')
      if (root.querySelector('#autocomplete-plant-escape-link-content')?.matches(':popover-open')) return 'the suggestions are still open'
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      return box.value === '/docs/z' || `the box holds ${JSON.stringify(box.value)}`
    },
  },
]
