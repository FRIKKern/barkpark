// Real-key steps for the message box. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline. The check focuses the part's heading first. The info, success and no-tone boxes hold no action, so the
// first Tab lands on the warning's action and the second on the danger box's; the third leaves the stage.

/** Log every click on an action, by its id. */
export function setup(root, h) {
  h.state.clicks = []
  for (const b of root.querySelectorAll('button[id]')) b.addEventListener('click', () => h.state.clicks.push(b.id))
}

export const steps = [
  {
    name: 'Each message’s aria-describedby gives its body',
    expect: (root) => {
      const bodies = {
        info: 'Barkifact serves pages from this box. A sandbox host keeps them apart from the Studio, and stays an upgrade.',
        success: 'It reads the shared sheet every hour, the first time within a minute.',
        warning: 'Add the address to send events to before you turn them on.',
        danger: 'The page server did not answer in 10 seconds. Nothing was changed.',
        plain: 'They get the next page when it is published.',
      }
      for (const [tone, words] of Object.entries(bodies)) {
        const id = 'message-box-' + tone
        const box = root.querySelector('#' + id)
        if (box?.getAttribute('aria-describedby') !== id + '-body') return id + ' has the wrong description id'
        if (box.querySelector('#' + id + '-body')?.textContent !== words) return id + ' lost its description'
      }
      return true
    },
  },
  {
    name: 'Tab passes the boxes with no action and reaches the warning\'s action, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#message-box-warning-action')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      for (const button of root.querySelectorAll('button')) {
        const { width, height } = button.getBoundingClientRect()
        if (width < 44 || height < 44) return `${button.id} too small at ${width} by ${height}`
      }
      return b.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: {
      '#message-box-warning-action': { role: 'button', name: 'Open settings' },
      '#message-box-info': { role: 'status', name: 'Pages open on this server' },
      '#message-box-success': { role: 'status', name: 'Sheets reader is on' },
      '#message-box-warning': { role: 'status', name: 'Webhooks need setup' },
      '#message-box-danger-action': { role: 'button', name: 'Try again' },
      '#message-box-danger': { role: 'alert', name: 'Barkifact could not start' },
      '#message-box-plain': { role: 'status', name: 'Two readers are waiting' },
    },
  },
  {
    name: 'Enter presses it',
    keys: ['Enter'],
    expect: (root, h) => h.state.clicks.join() === 'message-box-warning-action' || `clicks: ${h.state.clicks}`,
  },
  {
    name: 'Tab reaches the danger box\'s action, and Space presses it',
    keys: ['Tab', 'Space'],
    expect: (root, h) => {
      if (document.activeElement !== root.querySelector('#message-box-danger-action')) return `focus is on ${h.describe(document.activeElement)}`
      return h.state.clicks.join() === 'message-box-warning-action,message-box-danger-action' || `clicks: ${h.state.clicks}`
    },
  },
  {
    name: 'Tab leaves the stage',
    keys: ['Tab'],
    expect: (root, h) => !root.contains(document.activeElement) || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Each tone has a glyph of its own shape, a box with no tone looks like info, and danger alone draws a dashed edge',
    expect: (root) => {
      const boxes = [...root.querySelectorAll('[data-slot="message-box"]')]
      if (boxes.length !== 5) return 'missing message-box example'
      if (boxes.some((b) => b.querySelector('svg')?.getAttribute('aria-hidden') !== 'true')) return 'exposed glyph'
      const glyph = (b) => b.querySelector('path').getAttribute('d')
      const toned = boxes.filter((b) => b.dataset.tone)
      if (new Set(toned.map(glyph)).size !== 4) return 'two tones share a glyph'
      const [plain, info] = ['plain', 'info'].map((id) => root.querySelector('#message-box-' + id))
      if (plain.dataset.tone !== undefined) return 'the box with no tone names one'
      if (glyph(plain) !== glyph(info)) return 'the box with no tone has another glyph than info'
      for (const key of ['backgroundColor', 'color', 'borderTopColor']) {
        if (getComputedStyle(plain)[key] !== getComputedStyle(info)[key]) return `the box with no tone has another ${key} than info`
      }
      for (const b of boxes) {
        const dashed = getComputedStyle(b).borderTopStyle === 'dashed'
        if (dashed !== (b.dataset.tone === 'danger')) return `${b.id} (${b.dataset.tone}) ${dashed ? 'draws' : 'does not draw'} a dashed edge`
      }
      return true
    },
  },
]
