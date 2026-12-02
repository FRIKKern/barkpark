// Throwaway plant: ArrowDown and ArrowUp never reach UI SDK, so the arrows do not move the highlight.
export default function demo(root) {
  window.addEventListener('keydown', (event) => {
    if (root.contains(event.target) && ["ArrowDown", "ArrowUp"].includes(event.key)) { event.stopPropagation(); event.preventDefault() }
  }, true)
}
