// TEMPORARY plant (never to merge): ArrowRight on the File trigger does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'ArrowRight' && t.id === 'menubar-plant-right-file-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
