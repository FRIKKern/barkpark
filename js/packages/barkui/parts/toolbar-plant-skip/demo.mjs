// TEMPORARY plant (never to merge): the disabled Clear is set to be skipped (focusable-when-disabled false)
export default function (root) {
  root.querySelector('#toolbar-plant-skip-clear').parentElement.setAttribute('focusable-when-disabled', 'false')
}
