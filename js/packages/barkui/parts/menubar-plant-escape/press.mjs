// Real-key steps for the menubar. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the menubar's File trigger (the pinned rows are inert). Its triggers, in order: File, Edit and
// the disabled Share, which has no menu. File's items: New, Export (disabled).
// Edit's: Undo, Paste. UI SDK's menubar stops on a disabled trigger, which stays focusable and says it is disabled.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the menubar at the File trigger, its one Tab stop, focus-visible, no menu open',
    keys: ['Tab'],
    expect: (root, h) => {
      const file = root.querySelector('#menubar-plant-escape-file-trigger')
      if (document.activeElement !== file) return `focus is on ${h.describe(document.activeElement)}`
      if (!file.matches(':focus-visible')) return 'not :focus-visible'
      const stops = ['file', 'edit', 'share'].map((k) => root.querySelector(`#menubar-plant-escape-${k}-trigger`)).filter((el) => el.tabIndex >= 0)
      if (stops.length !== 1 || stops[0] !== file) return `Tab stops in the menubar: ${stops.map((el) => el.id).join(', ') || 'none'}`
      const open = root.querySelectorAll('#menubar-plant-escape-app [data-slot="menu-content"]:popover-open')
      return open.length === 0 || `open: ${[...open].map((e) => h.describe(e)).join(', ')}`
    },
    ax: {
      '#menubar-plant-escape-app': { role: 'menubar', name: 'Application' },
      '#menubar-plant-escape-file-trigger': { role: 'menuitem', name: 'File' },
      '#menubar-plant-escape-edit-trigger': { role: 'menuitem', name: 'Edit' },
      '#menubar-plant-escape-share-trigger': { role: 'menuitem', name: 'Share', disabled: true },
    },
  },
  {
    name: 'ArrowRight moves from the File trigger to Edit, focus-visible, no menu opening',
    keys: ['ArrowRight'],
    expect: (root, h) => {
      const edit = root.querySelector('#menubar-plant-escape-edit-trigger')
      if (document.activeElement !== edit) return `focus is on ${h.describe(document.activeElement)}`
      if (!edit.matches(':focus-visible')) return 'not :focus-visible'
      const open = root.querySelectorAll('#menubar-plant-escape-app [data-slot="menu-content"]:popover-open')
      return open.length === 0 || `open: ${[...open].map((e) => h.describe(e)).join(', ')}`
    },
  },
  {
    name: 'ArrowLeft moves from the Edit trigger back to File, focus-visible, no menu opening',
    keys: ['ArrowLeft'],
    expect: (root, h) => {
      const file = root.querySelector('#menubar-plant-escape-file-trigger')
      if (document.activeElement !== file) return `focus is on ${h.describe(document.activeElement)}`
      if (!file.matches(':focus-visible')) return 'not :focus-visible'
      const open = root.querySelectorAll('#menubar-plant-escape-app [data-slot="menu-content"]:popover-open')
      return open.length === 0 || `open: ${[...open].map((e) => h.describe(e)).join(', ')}`
    },
  },
  {
    name: 'Enter opens the File menu over the page, its trigger saying so, focus and the one highlight on its first item, New',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#menubar-plant-escape-file-content').matches(':popover-open')) return 'the File menu is not open'
      if (root.querySelector('#menubar-plant-escape-file-trigger').getAttribute('aria-expanded') !== 'true') return 'the File trigger does not say it is open'
      const first = root.querySelector('#menubar-plant-escape-file-new')
      if (document.activeElement !== first) return `focus is on ${h.describe(document.activeElement)}`
      const lit = root.querySelectorAll('#menubar-plant-escape-file-content [data-highlighted]')
      return (lit.length === 1 && lit[0] === first) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
    ax: { '#menubar-plant-escape-file-content': { role: 'menu', name: 'File' }, '#menubar-plant-escape-file-new': { role: 'menuitem', name: 'New' } },
  },
  {
    name: 'Escape closes the File menu, focus back on the File trigger, which says it is closed',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#menubar-plant-escape-file-content').matches(':popover-open')) return 'the File menu is still open'
      const file = root.querySelector('#menubar-plant-escape-file-trigger')
      if (document.activeElement !== file) return `focus is on ${h.describe(document.activeElement)}`
      return file.getAttribute('aria-expanded') === 'false' || 'the File trigger says it is open'
    },
  },
  {
    name: 'ArrowDown opens the File menu again, focus and the one highlight on its first item, New',
    keys: ['ArrowDown'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#menubar-plant-escape-file-content').matches(':popover-open')) return 'the File menu is not open'
      const first = root.querySelector('#menubar-plant-escape-file-new')
      if (document.activeElement !== first) return `focus is on ${h.describe(document.activeElement)}`
      const lit = root.querySelectorAll('#menubar-plant-escape-file-content [data-highlighted]')
      return (lit.length === 1 && lit[0] === first) || `highlighted: ${[...lit].map((e) => h.describe(e)).join(', ') || 'nothing'}`
    },
  },
  {
    name: 'ArrowRight in the open File menu closes it and opens the Edit menu, its trigger saying so, focus on its first item, Undo',
    keys: ['ArrowRight'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#menubar-plant-escape-file-content').matches(':popover-open')) return 'the File menu is still open'
      if (!root.querySelector('#menubar-plant-escape-edit-content').matches(':popover-open')) return 'the Edit menu is not open'
      if (root.querySelector('#menubar-plant-escape-edit-trigger').getAttribute('aria-expanded') !== 'true') return 'the Edit trigger does not say it is open'
      const first = root.querySelector('#menubar-plant-escape-edit-undo')
      return document.activeElement === first || `focus is on ${h.describe(document.activeElement)}`
    },
    ax: { '#menubar-plant-escape-edit-content': { role: 'menu', name: 'Edit' }, '#menubar-plant-escape-edit-undo': { role: 'menuitem', name: 'Undo' } },
  },
  {
    name: 'Escape closes the Edit menu, focus back on the Edit trigger, which says it is closed',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#menubar-plant-escape-edit-content').matches(':popover-open')) return 'the Edit menu is still open'
      const edit = root.querySelector('#menubar-plant-escape-edit-trigger')
      if (document.activeElement !== edit) return `focus is on ${h.describe(document.activeElement)}`
      return edit.getAttribute('aria-expanded') === 'false' || 'the Edit trigger says it is open'
    },
  },
  {
    name: 'ArrowRight moves from the Edit trigger to the disabled Share, which says it is disabled',
    keys: ['ArrowRight'],
    expect: (root, h) => {
      const share = root.querySelector('#menubar-plant-escape-share-trigger')
      if (document.activeElement !== share) return `focus is on ${h.describe(document.activeElement)}`
      if (share.getAttribute('aria-disabled') !== 'true') return `aria-disabled is ${share.getAttribute('aria-disabled')}`
      return share.hasAttribute('data-disabled') || 'no data-disabled'
    },
  },
  {
    name: 'ArrowDown on the disabled Share opens nothing, focus staying there',
    keys: ['ArrowDown'],
    wait: 300,
    expect: (root, h) => {
      const share = root.querySelector('#menubar-plant-escape-share-trigger')
      if (document.activeElement !== share) return `focus is on ${h.describe(document.activeElement)}`
      if (share.getAttribute('aria-expanded') !== 'false') return 'the Share trigger says it is open'
      const open = root.querySelectorAll('#menubar-plant-escape-app [data-slot="menu-content"]:popover-open')
      return open.length === 0 || `open: ${[...open].map((e) => h.describe(e)).join(', ')}`
    },
  },
]
