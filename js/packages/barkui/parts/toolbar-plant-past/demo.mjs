// TEMPORARY plant (never to merge): ArrowRight on the disabled Clear does nothing, so focus never goes past it
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'ArrowRight' && t.id === 'toolbar-plant-past-clear') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
