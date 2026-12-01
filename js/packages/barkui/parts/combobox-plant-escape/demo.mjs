// Planted break, throwaway only: blocks Escape in the Section box once Enter has been pressed there, so the press rows cannot close the list by it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-escape-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'Escape' && armed) {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
