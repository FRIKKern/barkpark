// Real-key steps for the message box. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline. The check focuses the part's heading first. The info and success boxes hold no action, so the
// first Tab lands on the warning's action and the second on the error's; the third leaves the stage.

/** Log every click on an action, by its id. */
export function setup(root, h) {
  h.state.clicks = []
  for (const b of root.querySelectorAll('button[id]')) b.addEventListener('click', () => h.state.clicks.push(b.id))
}

export const steps = [
  {
    name: 'Tab passes the boxes with no action and reaches the warning\'s action, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#message-box-warn-action')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      for (const button of root.querySelectorAll('button')) {
        const { width, height } = button.getBoundingClientRect()
        if (width < 44 || height < 44) return `${button.id} too small at ${width} by ${height}`
      }
      return b.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: {
      '#message-box-warn-action': { role: 'button', name: 'Open settings' },
      '#message-box-info': { role: 'status', name: 'Pages open on this server' },
      '#message-box-success': { role: 'status', name: 'Sheets reader is on' },
      '#message-box-warn': { role: 'status', name: 'Webhooks need setup' },
      '#message-box-error-action': { role: 'button', name: 'Try again' },
      '#message-box-error': { role: 'alert', name: 'Barkifact could not start' },
    },
  },
  {
    name: 'Enter presses it',
    keys: ['Enter'],
    expect: (root, h) => h.state.clicks.join() === 'message-box-warn-action' || `clicks: ${h.state.clicks}`,
  },
  {
    name: 'Tab reaches the error\'s action, and Space presses it',
    keys: ['Tab', 'Space'],
    expect: (root, h) => {
      if (document.activeElement !== root.querySelector('#message-box-error-action')) return `focus is on ${h.describe(document.activeElement)}`
      return h.state.clicks.join() === 'message-box-warn-action,message-box-error-action' || `clicks: ${h.state.clicks}`
    },
  },
  {
    name: 'Tab leaves the stage',
    keys: ['Tab'],
    expect: (root, h) => !root.contains(document.activeElement) || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Each tone has a glyph of its own shape, and the error alone draws a dashed edge',
    expect: (root) => {
      const boxes = [...root.querySelectorAll('[data-slot="message-box"]')]
      if (boxes.length !== 4) return 'missing message-box example'
      if (boxes.some((b) => b.querySelector('svg')?.getAttribute('aria-hidden') !== 'true')) return 'exposed glyph'
      const shapes = new Set(boxes.map((b) => b.querySelector('path').getAttribute('d')))
      if (shapes.size !== boxes.length) return 'two tones share a glyph'
      for (const b of boxes) {
        const dashed = getComputedStyle(b).borderTopStyle === 'dashed'
        if (dashed !== (b.dataset.tone === 'error')) return `${b.id} (${b.dataset.tone}) ${dashed ? 'draws' : 'does not draw'} a dashed edge`
      }
      return true
    },
  },
]
