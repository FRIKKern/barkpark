// Throwaway plant: Enter never reaches UI SDK, so Enter takes nothing into the box.
export default function demo(root) {
  window.addEventListener('keydown', (event) => {
    if (root.contains(event.target) && ["Enter"].includes(event.key)) { event.stopPropagation(); event.preventDefault() }
  }, true)
}
