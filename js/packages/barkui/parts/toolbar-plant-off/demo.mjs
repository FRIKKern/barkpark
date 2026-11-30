// TEMPORARY plant (never to merge): Space on Bold while it is on does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === ' ' && t.id === 'toolbar-plant-off-bold' && t.getAttribute('aria-pressed') === 'true') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
