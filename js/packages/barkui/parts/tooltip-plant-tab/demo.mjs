// TEMPORARY plant (never to merge): the Italic button never hears focus move on to the Clear formatting button
export default function (root) {
  const win = root.ownerDocument.defaultView
  let replay = false
  const stop = (e) => {
    if (!replay && e.target.id === 'tooltip-plant-tab-italic-trigger' && e.relatedTarget?.id === 'tooltip-plant-tab-clear') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }
  for (const type of ['blur', 'focusout']) win.addEventListener(type, stop, true)
  win.addEventListener('focusout', (e) => {
    if (e.target.id !== 'tooltip-plant-tab-clear' || root.contains(e.relatedTarget)) return
    const italic = root.querySelector('#tooltip-plant-tab-italic-trigger')
    replay = true
    try {
      italic.dispatchEvent(new FocusEvent('blur', { relatedTarget: e.relatedTarget }))
      italic.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: e.relatedTarget }))
    } finally {
      replay = false
    }
  }, true)
}
