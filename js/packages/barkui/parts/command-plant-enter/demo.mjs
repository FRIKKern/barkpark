// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  // Plant (enter): this copy drops the Enter key before UI SDK sees it.
  root.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') { event.preventDefault(); event.stopPropagation() }
  }, true)
  const palette = root.querySelector('#command-plant-enter-palette')
  const out = root.querySelector('#command-plant-enter-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
