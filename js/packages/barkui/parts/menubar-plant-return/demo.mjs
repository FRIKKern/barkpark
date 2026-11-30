// TEMPORARY plant (never to merge): Escape in the open Edit menu closes it, then focus is taken off the Edit trigger
export default function (root) {
  root.ownerDocument.defaultView.addEventListener('keydown', (e) => { if (e.key === 'Escape' && e.target.closest('#menubar-plant-return-edit-content')) setTimeout(() => root.ownerDocument.activeElement?.blur(), 50) }, true)
}
