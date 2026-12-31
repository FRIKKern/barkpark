// Real-key steps for the status badge. `setup` and each `expect` run in an isolated world of the page (its DOM, none
// of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline. The check focuses the part's heading first. A badge is not a control, so the one Tab leaves the
// stage; the state is in the badge's words, and its glyph is hidden from a screen reader.

export function setup() {}

export const steps = [
  {
    name: 'Tab passes every badge by: none is a Tab stop',
    keys: ['Tab'],
    expect: (root, h) => !root.contains(document.activeElement) || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Each badge says its state in words, its glyph hidden, and danger alone draws a dashed edge',
    expect: (root) => {
      const want = { 'status-badge-on': 'On', 'status-badge-setup': 'Needs setup', 'status-badge-danger': 'Error', 'status-badge-off': 'Off' }
      for (const [id, words] of Object.entries(want)) {
        const b = root.querySelector(`#${id}`)
        if (b.dataset.tone !== ({ On: 'success', 'Needs setup': 'warning', Error: 'danger', Off: 'off' })[words]) return `${id} has the wrong tone`
        if (b.textContent.trim() !== words) return `${id} says "${b.textContent.trim()}", want "${words}"`
        if (b.querySelector('svg')?.getAttribute('aria-hidden') !== 'true') return `${id}'s glyph is not hidden from a screen reader`
        const dashed = getComputedStyle(b).borderTopStyle === 'dashed'
        if (dashed !== (b.dataset.tone === 'danger')) return `${id} (${b.dataset.tone}) ${dashed ? 'draws' : 'does not draw'} a dashed edge`
      }
      const long = root.querySelector('#status-badge-long')
      if (long.scrollWidth > long.clientWidth || long.scrollHeight > long.clientHeight) return 'badge text overflows'
      const shapes = new Set(Object.keys(want).map((id) => root.querySelector(`#${id} path`).getAttribute('d')))
      return shapes.size === 4 || 'two tones share a glyph'
    },
  },
]
