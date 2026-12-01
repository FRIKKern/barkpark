// Planted break, throwaway only: while the Section box holds sc, ArrowDown in it is blocked, so nothing is highlighted by it.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-highlight-section-input')
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => {
    if (e.target !== box) return
    if (e.key === 'ArrowDown' && box.value === 'sc') {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  }, true)
}
