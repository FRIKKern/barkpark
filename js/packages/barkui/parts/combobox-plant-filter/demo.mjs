// Planted break, throwaway only: blocks the s key in the Section box, so typing never filters.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-filter-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 's') {
      e.preventDefault()
      e.stopImmediatePropagation()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
