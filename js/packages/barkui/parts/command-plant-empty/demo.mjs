// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  // Plant (empty): this copy drops the z key before UI SDK sees it.
  root.addEventListener('keydown', (event) => {
    if (event.key === 'z') { event.preventDefault(); event.stopPropagation() }
  }, true)
  const palette = root.querySelector('#command-plant-empty-palette')
  const out = root.querySelector('#command-plant-empty-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
