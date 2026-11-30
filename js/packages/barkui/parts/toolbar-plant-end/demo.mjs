// TEMPORARY plant (never to merge): End in the toolbar does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'End' && t.closest('#toolbar-plant-end-format')) {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
