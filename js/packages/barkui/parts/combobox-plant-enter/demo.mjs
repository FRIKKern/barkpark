// Planted break, throwaway only: blocks Enter in the Section box, so nothing is chosen by it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-enter-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'Enter') {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
