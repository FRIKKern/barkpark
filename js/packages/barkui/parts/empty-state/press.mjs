// Real-key steps for the empty state. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline. The check focuses the part's heading first. The first Tab lands on the empty view's main action;
// the loading state holds none, so the second lands on the error's "Try again", and the third leaves the stage.

/** Log every click on an action, by its id. */
export function setup(root, h) {
  h.state.clicks = []
  for (const b of root.querySelectorAll('button[id]')) b.addEventListener('click', () => h.state.clicks.push(b.id))
}

export const steps = [
  {
    name: 'Tab reaches the main action, the ink button, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      if (root.querySelector('#empty-state-loading').hasAttribute('aria-busy')) return 'loading status has aria-busy'
      const b = root.querySelector('#empty-state-browse')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (b.dataset.variant !== 'solid') return 'the main action is not the solid ink button'
      for (const button of root.querySelectorAll('button')) {
        const { width, height } = button.getBoundingClientRect()
        if (width < 44 || height < 44) return `${button.id} too small at ${width} by ${height}`
      }
      return b.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: {
      '#empty-state-browse': { role: 'button', name: 'Browse add-ons' },
      '#empty-state-loading': { role: 'status' },
      '#empty-state-error': { role: 'alert' },
    },
  },
  {
    name: 'Enter presses it',
    keys: ['Enter'],
    expect: (root, h) => h.state.clicks.join() === 'empty-state-browse' || `clicks: ${h.state.clicks}`,
  },
  {
    name: 'Tab passes the loading state, which holds no action, and reaches "Try again"; Space presses it',
    keys: ['Tab', 'Space'],
    expect: (root, h) => {
      if (document.activeElement !== root.querySelector('#empty-state-retry')) return `focus is on ${h.describe(document.activeElement)}`
      return h.state.clicks.join() === 'empty-state-browse,empty-state-retry' || `clicks: ${h.state.clicks}`
    },
  },
  {
    name: 'Tab leaves the stage',
    keys: ['Tab'],
    expect: (root, h) => !root.contains(document.activeElement) || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'The error alone draws a dashed edge, and its glyph differs from the others',
    expect: (root) => {
      const boxes = [...root.querySelectorAll('[data-slot="empty-state"]')]
      const loading = root.querySelector('#empty-state-loading [data-slot="empty-state-glyph"]')
      if (matchMedia('(prefers-reduced-motion: reduce)').matches && getComputedStyle(loading).animationName !== 'none') return 'loading still turns'
      if (boxes.length !== 3) return 'missing empty-state example'
      if (boxes.some((b) => b.querySelector('svg')?.getAttribute('aria-hidden') !== 'true')) return 'exposed glyph'
      const shapes = new Set(boxes.map((b) => b.querySelector('path').getAttribute('d')))
      if (shapes.size !== boxes.length) return 'two states share a glyph'
      for (const b of boxes) {
        const dashed = getComputedStyle(b).borderTopStyle === 'dashed'
        if (dashed !== (b.dataset.state === 'error')) return `${b.id} ${dashed ? 'draws' : 'does not draw'} a dashed edge`
      }
      return true
    },
  },
]
