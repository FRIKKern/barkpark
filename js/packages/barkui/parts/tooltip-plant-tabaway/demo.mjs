// TEMPORARY plant (never to merge): focus moving on from the Bold button to the Italic one hides nothing: Bold never hears focus leave, Italic never hears it arrive
export default function (root) {
  const stop = (e) => {
    const t = e.target
    if ((t.id === 'tooltip-plant-tabaway-bold-trigger' && (e.type === 'blur' || e.type === 'focusout')) || (t.id === 'tooltip-plant-tabaway-italic-trigger' && (e.type === 'focus' || e.type === 'focusin'))) {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['blur', 'focusout', 'focus', 'focusin']) root.ownerDocument.defaultView.addEventListener(type, stop, true)
}
