// Showroom only: the command run is written out beside the palette, so a run can be seen.
export default function demo(root) {
  const palette = root.querySelector('#command-palette')
  const out = root.querySelector('#command-palette-ran')
  palette.addEventListener('action', (event) => {
    const item = palette.querySelector(`[data-slot="command-item"][value="${event.detail.value}"]`)
    out.textContent = `Ran ${item ? item.textContent.trim() : event.detail.value}`
  })
}
