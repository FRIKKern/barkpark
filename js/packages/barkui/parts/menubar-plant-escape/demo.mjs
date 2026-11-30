// TEMPORARY plant (never to merge): Escape in the open File menu does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'Escape' && t.closest('#menubar-plant-escape-file-content')) {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
