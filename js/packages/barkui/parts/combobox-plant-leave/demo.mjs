// Planted break, throwaway only: blocks Tab in the Section box once Enter has been pressed there, so focus stays in it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-leave-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'Tab' && armed) {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
