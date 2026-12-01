// Showroom only: "/" in the Note opens the block kinds. Choosing one takes the "/" and what was typed after it out of
// the Note, as an editor's slash menu does, and the block chosen is written out beside it, so a choice can be seen.
// The status is left empty, so UI SDK says the count and the keys in it a moment after typing pauses.
export default function demo(root) {
  // Planted break: the Escape key never reaches this copy's Note.
  const planted = root.querySelector('textarea[placeholder]')
  window.addEventListener('keydown', (event) => {
    if (event.target === planted && event.key === 'Escape') {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
  }, true)
  const menu = root.querySelector('#trigger-menu-plant-escape-blocks')
  const out = root.querySelector('#trigger-menu-plant-escape-blocks-chosen')
  menu.triggers = [{ char: '/', insert: () => '' }]
  menu.addEventListener('itemselect', (event) => {
    const item = root.querySelector(`#trigger-menu-plant-escape-blocks-content [data-slot="trigger-menu-item"][value="${event.detail.value}"]`)
    out.textContent = `Inserted ${item ? item.textContent.trim() : event.detail.value}`
  })
}
