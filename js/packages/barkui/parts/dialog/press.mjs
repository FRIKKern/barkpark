// Real-key steps for the dialog. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first;
// the first Tab lands on the Rename page trigger. Inside the open dialog the Tab order is Cancel, Rename, Close.

export function setup(root, h) {
  const box = root.querySelector('#dialog-rename-content')
  h.state.exits = []
  // Observe the real SDK from show to hide, including removal and replacement in a single task.
  let lost
  const record = (changes) => { if (changes.some((c) => c.oldValue === null)) lost = true }
  const watch = new MutationObserver(record)
  box.addEventListener('beforetoggle', (event) => {
    if (event.newState === 'open') {
      lost = !box.hasAttribute('popover')
      watch.observe(box, { attributeFilter: ['popover'], attributeOldValue: true })
    } else {
      record(watch.takeRecords())
      watch.disconnect()
      h.state.exits.push(lost || !box.hasAttribute('popover') ? 'lost popover' :
        box.hasAttribute('data-open') ? 'still data-open' : getComputedStyle(box).position)
    }
  })
}

export const steps = [
  {
    name: 'Tab reaches the Rename page trigger, focus-visible, the dialog closed',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#dialog-rename-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is open'
      return t.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#dialog-rename-trigger': { role: 'button', name: 'Rename page' } },
  },
  {
    name: 'Enter opens the dialog over the page, focus on its first button',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      const box = root.querySelector('#dialog-rename-content')
      if (!box.matches(':popover-open')) return 'the dialog is not open'
      if (box.getAttribute('aria-modal') !== 'true') return 'the dialog does not say it is modal'
      if (!box.matches('[popover][data-open]') || getComputedStyle(box).position !== 'fixed') return 'expected a fixed open popover'
      if (!['auto', 'scroll'].includes(getComputedStyle(box).overflowY)) return 'the panel cannot scroll vertically'
      const words = document.createRange()
      words.selectNodeContents(root.querySelector('#dialog-rename-title'))
      const close = root.querySelector('#dialog-rename-close')
      const previous = box.getAttribute('dir')
      // Reduced motion gives every property a 0.01ms transition, so a new direction is still moving when read at once.
      const settle = () => box.getAnimations({ subtree: true }).forEach((a) => a.finish())
      try {
        for (const dir of ['ltr', 'rtl']) {
          box.dir = dir
          settle()
          const title = words.getBoundingClientRect()
          const cross = close.getBoundingClientRect()
          if (getComputedStyle(close).direction !== dir || !title.width || !cross.width) return `cannot measure the cross in ${dir}`
          if (dir === 'rtl' ? cross.right > title.left : cross.left < title.right) return `cross is not past the title in ${dir}`
        }
      } finally {
        if (previous === null) box.removeAttribute('dir')
        else box.setAttribute('dir', previous)
        settle()
      }
      const first = root.querySelector('#dialog-rename-cancel')
      return document.activeElement === first || `focus is on ${h.describe(document.activeElement)}`
    },
    ax: { '#dialog-rename-content': { role: 'dialog', name: 'Rename page' } },
  },
  {
    name: 'Tab moves through the open dialog and from its last button back to its first, never leaving it',
    keys: ['Tab', 'Tab', 'Tab'],
    expect: (root, h) => {
      if (!root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is not open'
      const first = root.querySelector('#dialog-rename-cancel')
      return document.activeElement === first || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Escape closes it, focus back on the trigger',
    keys: ['Escape'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is still open'
      if (h.state.exits.join() !== 'fixed') return `before hiding: ${h.state.exits.join() || 'no close seen'}`
      const t = root.querySelector('#dialog-rename-trigger')
      return document.activeElement === t || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Space opens it again, focus on its first button',
    keys: ['Space'],
    wait: 300,
    expect: (root, h) => {
      if (!root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is not open'
      const first = root.querySelector('#dialog-rename-cancel')
      return document.activeElement === first || `focus is on ${h.describe(document.activeElement)}`
    },
  },
  {
    name: 'Shift+Tab from its first button goes round to the close button, never leaving the dialog',
    keys: ['Shift+Tab'],
    expect: (root, h) => {
      if (!root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is not open'
      const close = root.querySelector('#dialog-rename-close')
      return document.activeElement === close || `focus is on ${h.describe(document.activeElement)}`
    },
    ax: { '#dialog-rename-close': { role: 'button', name: 'Close' } },
  },
  {
    name: 'Enter on the close button closes it, focus back on the trigger',
    keys: ['Enter'],
    wait: 300,
    expect: (root, h) => {
      if (root.querySelector('#dialog-rename-content').matches(':popover-open')) return 'the dialog is still open'
      if (h.state.exits.join() !== 'fixed,fixed') return `before hiding: ${h.state.exits.join() || 'no close seen'}`
      const t = root.querySelector('#dialog-rename-trigger')
      return document.activeElement === t || `focus is on ${h.describe(document.activeElement)}`
    },
  },
]
