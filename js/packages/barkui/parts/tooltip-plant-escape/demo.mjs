// TEMPORARY plant (never to merge): Escape on the Italic button does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'Escape' && t.id === 'tooltip-plant-escape-italic-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['keydown', 'keyup']) root.ownerDocument.defaultView.addEventListener(type, stop, true)
}
