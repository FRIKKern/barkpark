// Planted break, throwaway only: each time the Section box takes focus it is made to show Bo instead of Books.
export default function demo(root) {
  const box = root.querySelector('#combobox-plant-reach-section-input')
  box.addEventListener('focus', () => {
    box.value = 'Bo'
  })
}
