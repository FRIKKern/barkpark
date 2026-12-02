// Throwaway plant: typing (the input event) never reaches UI SDK, so typing does not open the suggestions.
export default function demo(root) {
  window.addEventListener('input', (event) => {
    if (root.contains(event.target)) { event.stopPropagation() }
  }, true)
}
