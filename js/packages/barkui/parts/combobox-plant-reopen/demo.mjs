// Planted break, throwaway only: blocks ArrowDown in the Section box once Enter has been pressed there, so the list does not open again by it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-reopen-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'ArrowDown' && armed) {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
