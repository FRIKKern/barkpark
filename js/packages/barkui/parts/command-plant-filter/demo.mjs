// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  // Plant (filter): this copy turns UI SDK's filtering off, so typing narrows nothing.
  root.querySelector('#command-plant-filter-palette').filter = false
  const palette = root.querySelector('#command-plant-filter-palette')
  const out = root.querySelector('#command-plant-filter-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
