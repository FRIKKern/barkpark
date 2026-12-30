import { announce } from '../sdk/overlay/trigger-menu.mjs'

// The canvas owns the query, ranking, pack checks and document edits. Give
// Trigger Menu a read-only view of this offer, never the document itself.
function show(event) {
  event.preventDefault()
  const { input, rect, items, query, empty, signal, dismiss, composing } = event.detail
  const aria = ['aria-controls', 'aria-activedescendant', 'aria-autocomplete', 'aria-haspopup']
    .map((name) => [name, input.getAttribute(name)])
  const menu = document.createElement('ui-trigger-menu')
  menu.innerHTML = `
    <ui-trigger-menu-status></ui-trigger-menu-status>
    <ui-trigger-menu-content>
      <ui-trigger-menu-list></ui-trigger-menu-list>
    </ui-trigger-menu-content>`
  // Supplying the status text stops the SDK counting the disabled row.
  if (!items.length) menu.querySelector('ui-trigger-menu-status').textContent = empty
  const groups = []
  items.forEach(({ group, label }, index) => {
    if (groups.at(-1)?.label !== group) groups.push({ type: 'group', label: group, items: [] })
    groups.at(-1).items.push({ value: String(index), label })
  })
  const text = '/' + query.trim().replace(/\s+/g, ' ')
  menu.triggers = [{
    char: '/', boundary: 'start', spaces: true, pattern: /./u, maxLength: text.length,
    // Keep the list open and non-selectable even before the SDK mounts its popup.
    items: groups.length ? groups : [{ value: 'empty', label: empty, disabled: true }],
    filter: () => true,
  }]
  menu.editor = {
    // Closing can still write ARIA after the canvas has withdrawn this offer.
    get element() { return signal.aborted ? undefined : input },
    textBefore: () => ({ text, offset: 0 }),
    selection: () => ({ start: text.length, end: text.length }),
    rectAt: () => ({ x: rect.left, y: rect.top, width: 0, height: rect.bottom - rect.top }),
    composing,
    // Each edit aborts this offer and supplies a fresh one.
    subscribe: () => () => {},
    replace: () => {},
  }
  menu.addEventListener('itemselect', (pick) => {
    pick.preventDefault()
    items[pick.detail.value]?.choose()
  })
  menu.addEventListener('openchange', (change) => {
    if (!change.detail.value) dismiss()
  })
  signal.addEventListener('abort', () => {
    menu.api.close()
    menu.remove()
    for (const [name, value] of aria) {
      if (value === null) input.removeAttribute(name)
      else input.setAttribute(name, value)
    }
  }, { once: true })
  document.body.append(menu)
  if (!menu.api.setOpen(true)) return dismiss()
  // Before the status binds, the SDK queues a count in its shared live region.
  // Replace that pending announcement with the canvas's own words.
  if (!items.length) announce(empty)
}

// Bind one canvas. Removing the binding restores the previous menu mode.
export function attachSlashMenu(canvas) {
  const previous = canvas.getAttribute('slash-menu')
  let active
  const present = (event) => {
    if (event.target !== event.currentTarget) return
    if (event.defaultPrevented) return
    active = event.detail.dismiss
    event.detail.signal.addEventListener('abort', () => { active = undefined }, { once: true })
    show(event)
  }
  canvas.addEventListener('bp-canvas-slash-menu', present)
  canvas.setAttribute('slash-menu', 'host')
  return () => {
    canvas.removeEventListener('bp-canvas-slash-menu', present)
    active?.()
    if (canvas.getAttribute('slash-menu') !== 'host') return
    if (previous === null) canvas.removeAttribute('slash-menu')
    else canvas.setAttribute('slash-menu', previous)
  }
}
