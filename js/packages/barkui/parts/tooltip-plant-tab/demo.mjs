// TEMPORARY plant (never to merge): the Italic button never hears focus leave it, so its tooltip stays shown when Tab moves on
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (t.id === 'tooltip-plant-tab-italic-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['blur', 'focusout']) root.ownerDocument.defaultView.addEventListener(type, stop, true)
}
