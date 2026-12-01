// Showroom only: "/" in the Note opens the block kinds. Choosing one takes the "/" and what was typed after it out of
// the Note, as an editor's slash menu does, and the block chosen is written out beside it, so a choice can be seen.
// The status has words of its own, so UI SDK leaves it alone and nothing in it changes on a timer (see notCovered):
// an empty status took UI SDK's count 350 ms after typing stopped, which the check read as a reader's change and
// redded the phone light (job 142826981401; the check fix is task-d0e62209a1f499dd). It is written here, as the
// list opens and closes, for screen readers.
export default function demo(root) {
  // Planted break: the ArrowDown key never reaches this copy's Note.
  const planted = root.querySelector('textarea[placeholder]')
  window.addEventListener('keydown', (event) => {
    if (event.target === planted && event.key === 'ArrowDown') {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
  }, true)
  const menu = root.querySelector('#trigger-menu-plant-arrow-blocks')
  const out = root.querySelector('#trigger-menu-plant-arrow-blocks-chosen')
  const status = root.querySelector('#trigger-menu-plant-arrow-blocks-status')
  menu.triggers = [{ char: '/', insert: () => '' }]
  menu.addEventListener('openchange', (event) => {
    status.textContent = event.detail.value ? 'Block kinds listed. Up and Down to choose, Enter to insert, Escape to close' : 'No block kinds listed'
  })
  menu.addEventListener('itemselect', (event) => {
    const item = root.querySelector(`#trigger-menu-plant-arrow-blocks-content [data-slot="trigger-menu-item"][value="${event.detail.value}"]`)
    out.textContent = `Inserted ${item ? item.textContent.trim() : event.detail.value}`
  })
}
