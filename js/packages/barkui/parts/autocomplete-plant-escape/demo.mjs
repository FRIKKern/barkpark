// Throwaway plant: Escape never reaches UI SDK, so Escape does not close the suggestions.
export default function demo(root) {
  window.addEventListener('keydown', (event) => {
    if (root.contains(event.target) && ["Escape"].includes(event.key)) { event.stopPropagation(); event.preventDefault() }
  }, true)
}
