// TEMPORARY plant (never to merge): Escape on the Bold button does nothing
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (e.key === 'Escape' && t.id === 'tooltip-plant-escape-bold-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['keydown', 'keyup']) root.ownerDocument.defaultView.addEventListener(type, stop, true)
}
