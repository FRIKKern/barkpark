// TEMPORARY plant (never to merge): ArrowDown on the File trigger does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'ArrowDown' && t.id === 'menubar-plant-down-file-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
