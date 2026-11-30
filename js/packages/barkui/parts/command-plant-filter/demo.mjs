// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  // Plant (filter): this copy drops the t key before UI SDK sees it.
  root.addEventListener('keydown', (event) => {
    if (event.key === 't') { event.preventDefault(); event.stopPropagation() }
  }, true)
  const palette = root.querySelector('#command-plant-filter-palette')
  const out = root.querySelector('#command-plant-filter-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
