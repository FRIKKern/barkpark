// Real-key steps for the toolbar. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the format toolbar's first control, Bold. Its controls, in order: Bold, Italic (on), Code,
// Link, Clear (disabled), Help (a link). UI SDK's toolbar arrows stop on a disabled control, which stays focusable
// and says it is disabled (aria-disabled), as the toolbar pattern asks; Space there presses nothing.

/** Count every click that reaches the stage, by the id of the control it came from. */
export function setup(root, h) {
  h.state.clicks = []
  root.addEventListener('click', (event) => h.state.clicks.push(event.target.closest('[id]')?.id ?? '?'))
}

export const steps = [
  {
    name: 'Tab reaches the format toolbar at Bold, its one Tab stop, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#toolbar-plant-reach-bold')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (!b.matches(':focus-visible')) return 'not :focus-visible'
      const stops = ['bold', 'italic', 'code', 'link', 'clear', 'help'].map((k) => root.querySelector(`#toolbar-plant-reach-${k}`)).filter((el) => el.tabIndex >= 0)
      return (stops.length === 1 && stops[0] === b) || `Tab stops in the toolbar: ${stops.map((el) => el.id).join(', ') || 'none'}`
    },
    ax: {
      '#toolbar-plant-reach-format': { role: 'toolbar', name: 'Format' },
      '#toolbar-plant-reach-format-style': { role: 'group', name: 'Text style' },
      '#toolbar-plant-reach-bold': { role: 'button', name: 'Bold', pressed: 'false' },
      '#toolbar-plant-reach-italic': { role: 'button', name: 'Italic', pressed: 'true' },
      '#toolbar-plant-reach-clear': { role: 'button', name: 'Clear', disabled: true },
      '#toolbar-plant-reach-help': { role: 'link', name: 'Help' },
      '#toolbar-plant-reach-format-separator': { role: 'separator' },
    },
  },
  {
    name: 'Space turns Bold on',
    keys: ['Space'],
    expect: (root, h) => {
      const b = root.querySelector('#toolbar-plant-reach-bold')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (b.getAttribute('aria-pressed') !== 'true') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      return b.hasAttribute('data-pressed') || 'no data-pressed'
    },
    ax: { '#toolbar-plant-reach-bold': { role: 'button', name: 'Bold', pressed: 'true' } },
  },
  {
    name: 'Space turns Bold off again',
    keys: ['Space'],
    expect: (root, h) => {
      const b = root.querySelector('#toolbar-plant-reach-bold')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (b.getAttribute('aria-pressed') !== 'false') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      return !b.hasAttribute('data-pressed') || 'data-pressed is still there'
    },
    ax: { '#toolbar-plant-reach-bold': { role: 'button', name: 'Bold', pressed: 'false' } },
  },
  {
    name: 'ArrowRight moves from Bold to Italic and turns neither',
    keys: ['ArrowRight'],
    expect: (root, h) => {
      const i = root.querySelector('#toolbar-plant-reach-italic')
      if (document.activeElement !== i) return `focus is on ${h.describe(document.activeElement)}`
      if (!i.matches(':focus-visible')) return 'not :focus-visible'
      const bold = root.querySelector('#toolbar-plant-reach-bold').getAttribute('aria-pressed')
      const italic = i.getAttribute('aria-pressed')
      return (bold === 'false' && italic === 'true') || `Bold aria-pressed ${bold}, Italic aria-pressed ${italic}`
    },
  },
  {
    name: 'ArrowRight twice moves on through Code to Link',
    keys: ['ArrowRight', 'ArrowRight'],
    expect: (root, h) => document.activeElement === root.querySelector('#toolbar-plant-reach-link') || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'ArrowRight stops on the disabled Clear, which says it is disabled',
    keys: ['ArrowRight'],
    expect: (root, h) => {
      const c = root.querySelector('#toolbar-plant-reach-clear')
      if (document.activeElement !== c) return `focus is on ${h.describe(document.activeElement)}`
      if (c.getAttribute('aria-disabled') !== 'true') return `aria-disabled is ${c.getAttribute('aria-disabled')}`
      return c.hasAttribute('data-disabled') || 'no data-disabled'
    },
    ax: { '#toolbar-plant-reach-clear': { role: 'button', name: 'Clear', disabled: true } },
  },
  {
    name: 'Space on the disabled Clear presses nothing',
    keys: ['Space'],
    expect: (root, h) => {
      if (document.activeElement !== root.querySelector('#toolbar-plant-reach-clear')) return `focus is on ${h.describe(document.activeElement)}`
      return !h.state.clicks.includes('toolbar-clear') || `clicks: ${h.state.clicks.join(', ')}`
    },
  },
  {
    name: 'ArrowRight goes on past the disabled Clear to the Help link',
    keys: ['ArrowRight'],
    expect: (root, h) => document.activeElement === root.querySelector('#toolbar-plant-reach-help') || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Home moves to the first control, Bold',
    keys: ['Home'],
    expect: (root, h) => document.activeElement === root.querySelector('#toolbar-plant-reach-bold') || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'End moves to the last control, the Help link',
    keys: ['End'],
    expect: (root, h) => document.activeElement === root.querySelector('#toolbar-plant-reach-help') || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Tab leaves the format toolbar after one stop, for the disabled toolbar at its Bold',
    keys: ['Tab'],
    expect: (root, h) => document.activeElement === root.querySelector('#toolbar-plant-reach-locked-bold') || `focus is on ${h.describe(document.activeElement)}`,
    ax: {
      '#toolbar-plant-reach-locked': { role: 'toolbar', name: 'Locked format' },
      '#toolbar-plant-reach-locked-bold': { role: 'button', name: 'Bold', pressed: 'true', disabled: true },
    },
  },
  {
    name: 'Space on the disabled toolbar leaves its Bold on',
    keys: ['Space'],
    expect: (root, h) => {
      const b = root.querySelector('#toolbar-plant-reach-locked-bold')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      return b.getAttribute('aria-pressed') === 'true' || `aria-pressed is ${b.getAttribute('aria-pressed')}`
    },
  },
]
