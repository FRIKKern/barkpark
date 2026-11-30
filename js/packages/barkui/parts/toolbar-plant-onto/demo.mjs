// TEMPORARY plant (never to merge): ArrowRight on Link does nothing, so focus never reaches the disabled Clear
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'ArrowRight' && t.id === 'toolbar-plant-onto-link') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  root.ownerDocument.defaultView.addEventListener('keydown', stop, true)
  root.ownerDocument.defaultView.addEventListener('keyup', stop, true)
}
