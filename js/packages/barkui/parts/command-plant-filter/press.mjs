// Real-key steps for the command list. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the search box (the pinned rows are inert), which is empty. The commands, in order: Bold, Italic
// (Format), then Link, Image (disabled), Table (Insert). UI SDK highlights the first enabled command that shows,
// passes over a disabled one with the arrows, and filters fuzzily, keeping the composed order. Focus stays in the
// search box throughout: the list is pointed at by aria-activedescendant, never focused.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the search box, focus-visible, all five commands shown, Bold highlighted',
    keys: ['Tab'],
    expect: (root, h) => {
      const input = root.querySelector('#command-plant-filter-palette-input')
      if (document.activeElement !== input) return `focus is on ${h.describe(document.activeElement)}`
      if (input.value !== '') return `the search box holds ${JSON.stringify(input.value)}`
      const shown = [...root.querySelectorAll('#command-plant-filter-palette [data-slot="command-item"]:not([hidden])')].map((e) => e.getAttribute('value'))
      if (shown.join(',') !== 'bold,italic,link,image,table') return `shown: ${shown.join(', ') || 'nothing'}`
      const lit = root.querySelectorAll('#command-plant-filter-palette [data-highlighted]')
      if (!(lit.length === 1 && lit[0].getAttribute('value') === 'bold')) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return input.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#command-plant-filter-palette-input': { role: 'combobox', name: 'Search commands' } },
  },
  {
    name: 'Three ArrowDown presses move the highlight from Bold past the disabled Image to Table, focus kept in the search box',
    keys: ['ArrowDown', 'ArrowDown', 'ArrowDown'],
    expect: (root, h) => {
      const input = root.querySelector('#command-plant-filter-palette-input')
      if (document.activeElement !== input) return `focus is on ${h.describe(document.activeElement)}`
      const table = root.querySelector('#command-plant-filter-palette [value="table"]')
      const lit = root.querySelectorAll('#command-plant-filter-palette [data-highlighted]')
      if (!(lit.length === 1 && lit[0] === table)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return input.getAttribute('aria-activedescendant') === table.id || `aria-activedescendant is ${input.getAttribute('aria-activedescendant')}, not ${table.id}`
    },
    ax: {
      '#command-plant-filter-palette-option-table': { role: 'option', name: 'Table' },
      '#command-plant-filter-palette-option-image': { role: 'option', name: 'Image', disabled: true },
    },
  },
  {
    name: 'Enter runs the highlighted Table: the page shows Ran Table, focus kept in the search box',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      const input = root.querySelector('#command-plant-filter-palette-input')
      if (document.activeElement !== input) return `focus is on ${h.describe(document.activeElement)}`
      const ran = root.querySelector('#command-plant-filter-palette-ran').textContent.trim()
      return ran === 'Ran Table' || `the page shows "${ran}"`
    },
  },
  {
    name: 'Typing ta in the search box filters the list to Italic and Table, the other commands hidden, Italic highlighted',
    keys: ['t', 'a'],
    wait: 300,
    expect: (root, h) => {
      const input = root.querySelector('#command-plant-filter-palette-input')
      if (document.activeElement !== input) return `focus is on ${h.describe(document.activeElement)}`
      if (input.value !== 'ta') return `the search box holds ${JSON.stringify(input.value)}`
      const shown = [...root.querySelectorAll('#command-plant-filter-palette [data-slot="command-item"]:not([hidden])')].map((e) => e.getAttribute('value'))
      if (shown.join(',') !== 'italic,table') return `shown: ${shown.join(', ') || 'nothing'}`
      const lit = root.querySelectorAll('#command-plant-filter-palette [data-highlighted]')
      return (lit.length === 1 && lit[0].getAttribute('value') === 'italic') || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'Typing z after ta matches nothing: no command shown, the empty line says No command matches',
    keys: ['z'],
    wait: 300,
    expect: (root, h) => {
      const input = root.querySelector('#command-plant-filter-palette-input')
      if (document.activeElement !== input) return `focus is on ${h.describe(document.activeElement)}`
      if (input.value !== 'taz') return `the search box holds ${JSON.stringify(input.value)}`
      const shown = [...root.querySelectorAll('#command-plant-filter-palette [data-slot="command-item"]:not([hidden])')]
      if (shown.length) return `shown: ${shown.map((e) => h.describe(e)).join(', ')}`
      const empty = root.querySelector('#command-plant-filter-palette-empty')
      if (!empty.hasAttribute('data-empty')) return 'the empty line is not marked data-empty'
      if (!empty.getClientRects().length) return 'the empty line has no box'
      return empty.textContent.trim() === 'No command matches' || `the empty line says "${empty.textContent.trim()}"`
    },
  },
]
