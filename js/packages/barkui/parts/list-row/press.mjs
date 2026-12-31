// Real-key steps for the list row. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent alone,
// so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the browser's
// own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the first Tab
// lands on the first row's main button (the pinned rows are inert). In each row Tab goes from the main button to the
// row's own action, then on to the next row. The locked row is disabled, its main button and its action both, so Tab
// passes it by. The part wires no behaviour of its own: the app that holds the list opens a row and moves
// aria-current, so the steps hold the order, the names and the states as printed.

/** Log every click on a button in the stage, by its id, so a step can tell a disabled row took none. */
export function setup(root, h) {
  h.state.clicks = []
  for (const b of root.querySelectorAll('button[id]')) b.addEventListener('click', () => h.state.clicks.push(b.id))
}

export const steps = [
  {
    name: 'Each row’s aria-describedby gives its line and meta, in order',
    expect: (root) => {
      const rows = {
        barkifact: ['Pages a seated viewer can open', 'v1.4'],
        sheets: ['Reads a shared sheet into a dataset every hour', 'v0.9'],
        webhooks: ['Needs the sandbox, which this server does not run', 'locked'],
      }
      for (const [key, [line, meta]] of Object.entries(rows)) {
        const id = 'list-row-' + key
        const button = root.querySelector('#' + id)
        if (button?.getAttribute('aria-describedby') !== id + '-line ' + id + '-meta') return id + ' has the wrong description ids'
        if (button.querySelector('#' + id + '-line')?.textContent !== line) return id + ' lost its description line'
        if (button.querySelector('#' + id + '-meta')?.textContent !== meta) return id + ' lost its meta'
      }
      return true
    },
  },
  {
    name: 'Tab reaches the current row, focus-visible, named by its title and marked current',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#list-row-barkifact')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (getComputedStyle(b).borderInlineStartStyle !== 'double') return 'current edge missing'
      if (b.getAttribute('aria-current') !== 'true') return `aria-current is ${b.getAttribute('aria-current')}`
      for (const button of root.querySelectorAll('button')) {
        const { width, height } = button.getBoundingClientRect()
        if (width < 44 || height < 44) return `${button.id} too small at ${width} by ${height}`
      }
      return b.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: {
      '#list-row-barkifact': { role: 'button', name: 'Barkifact' },
      '#list-row-barkifact-settings': { role: 'button', name: 'Barkifact settings' },
      '#list-row-sheets-settings': { role: 'button', name: 'Sheets reader settings' },
      '#list-row-webhooks-settings': { role: 'button', name: 'Webhooks settings', disabled: true },
      '#list-row-webhooks': { role: 'button', name: 'Webhooks', disabled: true },
    },
  },
  {
    name: 'Tab moves to the row\'s own action',
    keys: ['Tab'],
    expect: (root, h) => document.activeElement === root.querySelector('#list-row-barkifact-settings') || `focus is on ${h.describe(document.activeElement)}`,
  },
  {
    name: 'Space presses Settings alone',
    keys: ['Space'],
    expect: (root, h) => h.state.clicks.join() === 'list-row-barkifact-settings' || `clicks: ${h.state.clicks}`,
  },
  {
    name: 'Tab moves to the next row, which is not current',
    keys: ['Tab'],
    expect: (root, h) => {
      const b = root.querySelector('#list-row-sheets')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      return !b.hasAttribute('aria-current') || `aria-current is ${b.getAttribute('aria-current')}`
    },
    ax: { '#list-row-sheets': { role: 'button', name: 'Sheets reader' } },
  },
  {
    name: 'Enter presses the row\'s main button',
    keys: ['Enter'],
    expect: (root, h) => h.state.clicks.join() === 'list-row-barkifact-settings,list-row-sheets' || `clicks: ${h.state.clicks}`,
  },
  {
    name: 'Tab to its action, then Tab passes the locked row by: focus leaves the stage',
    keys: ['Tab', 'Tab'],
    expect: (root, h) => {
      const at = document.activeElement
      if (root.contains(at)) return `focus is on ${h.describe(at)}`
      const locked = root.querySelector('#list-row-webhooks')
      return (locked.disabled && root.querySelector('#list-row-webhooks-settings').disabled) || 'the locked row is not disabled'
    },
  },
  {
    name: 'A real click on the locked row does nothing',
    click: '#list-row-webhooks',
    expect: (root, h) => !h.state.clicks.includes('list-row-webhooks') || `clicks: ${h.state.clicks}`,
  },
]
