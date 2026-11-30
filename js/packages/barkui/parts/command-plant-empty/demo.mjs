// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  // Plant (empty): this copy puts a wordless copy in place of the empty line, so nothing matching says nothing.
  const empty = root.querySelector('#command-plant-empty-palette-empty')
  empty.replaceWith(empty.cloneNode(false))
  const palette = root.querySelector('#command-plant-empty-palette')
  const out = root.querySelector('#command-plant-empty-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
