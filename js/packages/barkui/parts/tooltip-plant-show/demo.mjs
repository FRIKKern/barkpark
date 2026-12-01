// TEMPORARY plant (never to merge): the Bold button never hears it take focus, so its tooltip does not show on Tab
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if (t.id === 'tooltip-plant-show-bold-trigger') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['focus', 'focusin']) root.ownerDocument.defaultView.addEventListener(type, stop, true)
}
