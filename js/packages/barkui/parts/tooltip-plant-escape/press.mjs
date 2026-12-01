// Real-key steps for the tooltip. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first;
// the first Tab lands on the Bold button (the pinned row is inert), the second on the Italic button, the third on
// the Clear formatting button, which names itself and has no tooltip. Each button's tooltip is shown while it is
// open in the top layer; the showroom sets UI SDK's open delay to 0. Escape comes before focus moves on, so the
// last step's tooltip can only hide because focus left its button: no other tooltip opens to take its place.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Bold button, focus-visible, and its tooltip shows over the page, the Italic one hidden',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-escape-bold-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (!t.matches(':focus-visible')) return 'not :focus-visible'
      if (!root.querySelector('#tooltip-plant-escape-bold-content').matches(':popover-open')) return 'the Bold tooltip is not shown'
      return !root.querySelector('#tooltip-plant-escape-italic-content').matches(':popover-open') || 'the Italic tooltip is shown'
    },
    ax: { '#tooltip-plant-escape-bold-trigger': { role: 'button', name: 'Bold' }, '#tooltip-plant-escape-bold-content': { role: 'tooltip', name: 'Bold' } },
  },
  {
    name: 'Escape hides the Bold tooltip, focus kept on the Bold button',
    keys: ['Escape'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-escape-bold-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#tooltip-plant-escape-bold-content').matches(':popover-open')) return 'the Bold tooltip is still shown'
      return !root.querySelector('#tooltip-plant-escape-italic-content').matches(':popover-open') || 'the Italic tooltip is shown'
    },
  },
  {
    name: 'Tab moves focus on to the Italic button and its tooltip shows, the Bold one still hidden',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-escape-italic-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (!root.querySelector('#tooltip-plant-escape-italic-content').matches(':popover-open')) return 'the Italic tooltip is not shown'
      return !root.querySelector('#tooltip-plant-escape-bold-content').matches(':popover-open') || 'the Bold tooltip is shown'
    },
    ax: { '#tooltip-plant-escape-italic-trigger': { role: 'button', name: 'Italic' } },
  },
  {
    name: 'Tab moves focus on from the Italic button to the Clear formatting button, which has no tooltip, and the Italic tooltip hides',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-escape-clear')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (t.closest('ui-tooltip, ui-tooltip-trigger')) return 'the Clear formatting button has a tooltip'
      if (root.querySelector('#tooltip-plant-escape-italic-content').matches(':popover-open')) return 'the Italic tooltip is still shown'
      const open = root.querySelector(':popover-open')
      return !open || `${h.describe(open)} is shown`
    },
    ax: { '#tooltip-plant-escape-clear': { role: 'button', name: 'Clear formatting' } },
  },
]
