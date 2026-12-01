// Real-key steps for the trigger menu. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the Note (the pinned rows are inert), which is empty. The block kinds, in order: Paragraph,
// Heading, Quote (Text), then Image, Video (disabled), File (Media). UI SDK highlights the first kind when the list
// opens; its arrows stop on a disabled kind, as the listbox pattern asks, and Enter there chooses nothing. Focus
// stays in the Note throughout: the list is pointed at by aria-controls, never focused.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Note, focus-visible, the list closed',
    keys: ['Tab'],
    expect: (root, h) => {
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (document.activeElement !== note) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is open'
      if (note.value !== '') return `the Note holds ${JSON.stringify(note.value)}`
      return note.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#trigger-menu-plant-escape-note': { role: 'textbox', name: 'Note' } },
  },
  {
    name: 'Typing / in the Note opens the list of block kinds over the page, Paragraph highlighted, focus kept in the Note',
    keys: ['/'],
    wait: 300,
    expect: (root, h) => {
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is not open'
      if (document.activeElement !== note) return `focus is on ${h.describe(document.activeElement)}`
      if (note.value !== '/') return `the Note holds ${JSON.stringify(note.value)}`
      const shown = [...root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-slot="trigger-menu-item"]:not([hidden])')]
      if (shown.length !== 6) return `${shown.length} block kinds are shown, not 6`
      const lit = root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-highlighted]')
      return (lit.length === 1 && lit[0] === root.querySelector('#trigger-menu-plant-escape-blocks-paragraph')) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
    ax: { '#trigger-menu-plant-escape-blocks-list': { role: 'listbox' }, '#trigger-menu-plant-escape-blocks-paragraph': { role: 'option', name: 'Paragraph' } },
  },
  {
    name: 'Four ArrowDown presses move the highlight from Paragraph to the disabled Video, focus kept in the Note',
    keys: ['ArrowDown', 'ArrowDown', 'ArrowDown', 'ArrowDown'],
    expect: (root, h) => {
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is not open'
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (document.activeElement !== note) return `focus is on ${h.describe(document.activeElement)}`
      const video = root.querySelector('#trigger-menu-plant-escape-blocks-video')
      const lit = root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-highlighted]')
      if (!(lit.length === 1 && lit[0] === video)) return `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
      return note.getAttribute('aria-activedescendant') === video.id || `aria-activedescendant is ${note.getAttribute('aria-activedescendant')}`
    },
    ax: { '#trigger-menu-plant-escape-blocks-video': { role: 'option', name: 'Video', disabled: true } },
  },
  {
    name: 'Enter on the disabled Video chooses nothing, the list stays open',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list closed'
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (note.value !== '/') return `the Note holds ${JSON.stringify(note.value)}`
      const shown = root.querySelector('#trigger-menu-plant-escape-blocks-chosen').textContent.trim()
      if (shown !== 'No block inserted yet') return `the page shows "${shown}"`
      return document.activeElement === note || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'ArrowUp moves the highlight back to Image',
    keys: ['ArrowUp'],
    expect: (root, h) => {
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is not open'
      const lit = root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-highlighted]')
      return (lit.length === 1 && lit[0] === root.querySelector('#trigger-menu-plant-escape-blocks-image')) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'Enter chooses Image: the list closes, the typed / leaves the Note, focus kept in it, the choice shown',
    keys: ['Enter'],
    wait: 500,
    expect: (root, h) => {
      if (root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is still open'
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (document.activeElement !== note) return `focus is on ${h.describe(document.activeElement)}`
      if (note.value !== '') return `the Note holds ${JSON.stringify(note.value)}`
      const shown = root.querySelector('#trigger-menu-plant-escape-blocks-chosen').textContent.trim()
      return shown === 'Inserted Image' || `the page shows "${shown}"`
    },
  },
  {
    name: 'Typing /he opens the list narrowed to Heading, highlighted',
    keys: ['/', 'h', 'e'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is not open'
      const shown = [...root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-slot="trigger-menu-item"]:not([hidden])')]
      if (!(shown.length === 1 && shown[0].id === 'trigger-menu-plant-escape-blocks-heading')) return `shown: ${shown.map((e) => h.describe(e)).join(', ') || 'nothing'}`
      const lit = root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-highlighted]')
      return (lit.length === 1 && lit[0] === shown[0]) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'Escape closes the list and keeps the typed /he in the Note, focus kept in it, nothing more chosen',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is still open'
      const note = root.querySelector('#trigger-menu-plant-escape-note')
      if (document.activeElement !== note) return `focus is on ${h.describe(document.activeElement)}`
      if (note.value !== '/he') return `the Note holds ${JSON.stringify(note.value)}`
      const shown = root.querySelector('#trigger-menu-plant-escape-blocks-chosen').textContent.trim()
      return shown === 'Inserted Image' || `the page shows "${shown}"`
    },
  },
  {
    name: 'Typing a space and /zz opens the list on its empty line, Nothing matches, no kind shown',
    keys: ['Space', '/', 'z', 'z'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#trigger-menu-plant-escape-blocks-content').matches(':popover-open')) return 'the list is not open'
      const empty = root.querySelector('#trigger-menu-plant-escape-blocks-empty')
      if (!empty.hasAttribute('data-empty')) return 'the empty line is not marked data-empty'
      if (empty.textContent.trim() !== 'Nothing matches') return `the empty line says "${empty.textContent.trim()}"`
      const shown = [...root.querySelectorAll('#trigger-menu-plant-escape-blocks-content [data-slot="trigger-menu-item"]:not([hidden])')]
      return shown.length === 0 || `shown: ${shown.map((e) => h.describe(e)).join(', ')}`
    },
  },
]
