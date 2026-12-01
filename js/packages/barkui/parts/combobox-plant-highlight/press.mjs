// Real-key steps for the combobox. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the first Tab
// lands on the Section box, the first control of the stage (the button beside each box is out of the tab order),
// which shows Books, its value, all of it selected as Tab leaves a text box. The sections, in order: Arts, Books,
// Science, Travel. The Desk box after it is disabled and the pinned rows are inert, so the last Tab leaves the
// stage. Until then focus stays in the box: the list is pointed at by aria-activedescendant, never focused.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Section box, focus-visible, showing Books, the list closed; the Desk box reads as a disabled combobox',
    keys: ['Tab'],
    expect: (root, h) => {
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is open'
      if (box.getAttribute('aria-expanded') !== 'false') return 'the box says its list is open'
      if (box.value !== 'Books') return `the box shows ${JSON.stringify(box.value)}`
      return box.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#combobox-plant-highlight-section-input': { role: 'combobox', name: 'Section' }, '#combobox-plant-highlight-desk-input': { role: 'combobox', name: 'Desk', disabled: true } },
  },
  {
    name: 'ArrowDown in the Section box opens the list over the page, all four sections shown, Arts highlighted, focus kept in the box',
    keys: ['ArrowDown'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is not open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.getAttribute('aria-expanded') !== 'true') return 'the box does not say its list is open'
      const shown = root.querySelectorAll('#combobox-plant-highlight-section-content [data-slot="combobox-item"]:not([hidden])')
      if (shown.length !== 4) return `${shown.length} sections are shown, not 4`
      const arts = root.querySelector('#combobox-plant-highlight-section-option-arts')
      const lit = root.querySelectorAll('#combobox-plant-highlight-section-content [data-highlighted]')
      if (!(lit.length === 1 && lit[0] === arts)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return box.getAttribute('aria-activedescendant') === arts.id || `aria-activedescendant is ${box.getAttribute('aria-activedescendant')}`
    },
    ax: { '#combobox-plant-highlight-section-list': { role: 'listbox' }, '#combobox-plant-highlight-section-option-arts': { role: 'option', name: 'Arts' } },
  },
  {
    name: 'Typing sc filters the list to Science alone, the list kept open, focus kept in the box',
    keys: ['s', 'c'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is not open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.value !== 'sc') return `the box holds ${JSON.stringify(box.value)}`
      const shown = [...root.querySelectorAll('#combobox-plant-highlight-section-content [data-slot="combobox-item"]:not([hidden])')]
      return (shown.length === 1 && shown[0].id === 'combobox-plant-highlight-section-option-science') || `shown: ${shown.map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'ArrowDown highlights Science, focus kept in the box',
    keys: ['ArrowDown'],
    expect: (root, h) => {
      if (!root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is not open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      const lit = root.querySelectorAll('#combobox-plant-highlight-section-content [data-highlighted]')
      return (lit.length === 1 && lit[0].id === 'combobox-plant-highlight-section-option-science') || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
    ax: { '#combobox-plant-highlight-section-option-science': { role: 'option', name: 'Science' } },
  },
  {
    name: 'Enter chooses Science: the list closes and the box shows Science, focus kept in it',
    keys: ['Enter'],
    wait: 500,
    expect: (root, h) => {
      if (root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is still open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.getAttribute('aria-expanded') !== 'false') return 'the box says its list is open'
      if (root.querySelector('#combobox-plant-highlight-section-option-science').getAttribute('aria-selected') !== 'true') return 'Science is not selected'
      if (root.querySelector('#combobox-plant-highlight-section-option-books').getAttribute('aria-selected') === 'true') return 'Books is still selected'
      return box.value === 'Science' || `the box shows ${JSON.stringify(box.value)}`
    },
  },
  {
    name: 'ArrowDown opens the list again, focus kept in the box',
    keys: ['ArrowDown'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is not open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      return document.activeElement === box || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Escape closes the list, the box still shows Science, focus kept in it',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#combobox-plant-highlight-section-content').matches(':popover-open')) return 'the list is still open'
      const box = root.querySelector('#combobox-plant-highlight-section-input')
      if (document.activeElement !== box) return `focus is on ${h.describe(document.activeElement)}`
      if (box.getAttribute('aria-expanded') !== 'false') return 'the box says its list is open'
      return box.value === 'Science' || `the box shows ${JSON.stringify(box.value)}`
    },
  },
  {
    name: 'Tab leaves the Section box and the stage, passing over the disabled Desk box',
    keys: ['Tab'],
    expect: (root, h) => {
      const at = document.activeElement
      if (at === root.querySelector('#combobox-plant-highlight-desk-input')) return 'focus is on the disabled Desk box'
      return !root.contains(at) || `focus is on ${h.describe(at)}`
    },
  },
]
