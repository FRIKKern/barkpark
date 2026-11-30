// TEMPORARY plant (never to merge): Space on Bold while it is off does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === ' ' && t.id === 'toolbar-plant-on-bold' && t.getAttribute('aria-pressed') === 'false') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
