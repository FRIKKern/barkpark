// Planted break, throwaway only: while the Section box holds sc, ArrowDown is swallowed and focus is taken out of the box, so nothing is highlighted from it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-highlight-section-input')
  let armed = false
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'ArrowDown' && box.value === 'sc') {
      e.preventDefault()
      e.stopImmediatePropagation()
      box.blur()
      return
    }
    if (e.key === 'Enter') armed = true
  }, true)
}
