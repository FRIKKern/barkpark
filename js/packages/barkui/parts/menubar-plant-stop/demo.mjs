// TEMPORARY plant (never to merge): once focus enters the menubar, Edit is made a second Tab stop, after UI SDK has set its stops
export default function (root) {
  root.querySelector('#menubar-plant-stop-app').addEventListener('focusin', () => setTimeout(() => root.querySelector('#menubar-plant-stop-edit-trigger').setAttribute('tabindex', '0'), 0))
}
