// TEMPORARY plant (never to merge): Enter on the File trigger does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'Enter' && t.id === 'menubar-plant-enter-file-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
