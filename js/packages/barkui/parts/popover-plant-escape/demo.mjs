// TEMPORARY plant (never to merge): Escape inside the open popover does nothing, so it stays open
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'Escape' && !!t.closest && !!t.closest('#popover-plant-escape-link-content')) {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
