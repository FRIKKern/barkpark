// Planted break, throwaway only: blocks ArrowDown in the Section box, so the list never opens by it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-open-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
