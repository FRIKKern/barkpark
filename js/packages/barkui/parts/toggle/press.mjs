// Real-key steps for the toggle. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline. The check focuses the part's heading first; the first Tab lands on Follow (off). Then Wrap
// lines (on), two disabled toggles that leave the Tab order, and Show hidden (off).

/** Log every pressedchange by the id of the toggle it came from. */
export function setup(root, h) {
  h.state.changes = []
  for (const el of root.querySelectorAll('ui-toggle')) el.addEventListener('pressedchange', () => h.state.changes.push(el.querySelector('button')?.id ?? '?'))
}

export const steps = [
  {
    name: 'Tab reaches Follow, off, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#toggle-follow')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      return b.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: {
      '#toggle-follow': { role: 'button', name: 'Follow', pressed: 'false' },
      '#toggle-wrap': { role: 'button', name: 'Wrap lines', pressed: 'true' },
      '#toggle-locked-off': { role: 'button', name: 'Notify', pressed: 'false', disabled: true },
      '#toggle-locked-on': { role: 'button', name: 'Pinned', pressed: 'true', disabled: true },
    },
  },
  {
    name: 'Space turns Follow on',
    keys: ['Space'],
    expect: (root) => {
      const b = root.querySelector('#toggle-follow')
      if (b.getAttribute('aria-pressed') !== 'true') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      return b.hasAttribute('data-pressed') || 'no data-pressed'
    },
    ax: { '#toggle-follow': { role: 'button', name: 'Follow', pressed: 'true' } },
  },
  {
    name: 'Enter turns Follow off again',
    keys: ['Enter'],
    expect: (root, h) => {
      const b = root.querySelector('#toggle-follow')
      if (b.getAttribute('aria-pressed') !== 'false') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      if (b.hasAttribute('data-pressed')) return 'data-pressed is still there'
      return h.state.changes.join() === 'toggle-follow,toggle-follow' || `changes: ${h.state.changes}`
    },
    ax: { '#toggle-follow': { role: 'button', name: 'Follow', pressed: 'false' } },
  },
  {
    name: 'Tab reaches Wrap lines, on, and Space turns it off',
    keys: ['Tab', 'Space'],
    expect: (root, h) => {
      const b = root.querySelector('#toggle-wrap')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      return b.getAttribute('aria-pressed') === 'false' || `aria-pressed is ${b.getAttribute('aria-pressed')}`
    },
  },
  {
    name: 'Space turns Wrap lines on again',
    keys: ['Space'],
    expect: (root) => root.querySelector('#toggle-wrap').getAttribute('aria-pressed') === 'true' || 'Wrap lines stayed off',
  },
  {
    name: 'Tab skips both disabled toggles, which say they are disabled',
    keys: ['Tab'],
    expect: (root, h) => {
      if (document.activeElement !== root.querySelector('#toggle-after')) return `focus is on ${h.describe(document.activeElement)}`
      for (const id of ['#toggle-locked-off', '#toggle-locked-on']) {
        const d = root.querySelector(id)
        if (!d.disabled && d.getAttribute('aria-disabled') !== 'true') return `${id} is neither disabled nor aria-disabled`
      }
      return true
    },
  },
  {
    name: 'A real click turns Show hidden on',
    click: '#toggle-after',
    expect: (root) => root.querySelector('#toggle-after').getAttribute('aria-pressed') === 'true' || 'a click left Show hidden off',
  },
  {
    name: 'A second click turns Show hidden off',
    click: '#toggle-after',
    expect: (root) => root.querySelector('#toggle-after').getAttribute('aria-pressed') === 'false' || 'a second click left Show hidden on',
  },
  {
    name: 'A real click on a disabled toggle turns nothing',
    click: '#toggle-locked-off',
    expect: (root, h) => {
      if (root.querySelector('#toggle-locked-off').getAttribute('aria-pressed') !== 'false') return 'the disabled toggle turned on'
      return !h.state.changes.includes('toggle-locked-off') || `changes: ${h.state.changes}`
    },
  },
]
