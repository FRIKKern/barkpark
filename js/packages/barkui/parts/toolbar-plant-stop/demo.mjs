// TEMPORARY plant (never to merge): once focus enters the toolbar, Code is made a second Tab stop, after UI SDK has set its stops
export default function (root) {
  root.querySelector('#toolbar-plant-stop-format').addEventListener('focusin', () => setTimeout(() => root.querySelector('#toolbar-plant-stop-code').setAttribute('tabindex', '0'), 0))
}
