// TEMPORARY plant (never to merge): Space on the Add link trigger does nothing, so the popover does not open
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === ' ' && t.id === 'popover-plant-space-link-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
