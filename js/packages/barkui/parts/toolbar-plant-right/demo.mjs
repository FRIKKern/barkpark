// TEMPORARY plant (never to merge): ArrowRight on Bold does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'ArrowRight' && t.id === 'toolbar-plant-right-bold') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
