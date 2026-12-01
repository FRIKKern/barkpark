// Real-key steps for the tooltip. `setup` and each `expect` run in an isolated world of the page (its DOM, none of
// its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first;
// the first Tab lands on the Bold button (the pinned row is inert), the second on the Italic button. Each button's
// tooltip is shown while it is open in the top layer; the showroom sets UI SDK's open delay to 0.

export function setup() {}

export const steps = [
  {
    name: 'Tab reaches the Bold button, focus-visible, and its tooltip shows over the page, the Italic one hidden',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-tabaway-bold-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (!t.matches(':focus-visible')) return 'not :focus-visible'
      if (!root.querySelector('#tooltip-plant-tabaway-bold-content').matches(':popover-open')) return 'the Bold tooltip is not shown'
      return !root.querySelector('#tooltip-plant-tabaway-italic-content').matches(':popover-open') || 'the Italic tooltip is shown'
    },
    ax: { '#tooltip-plant-tabaway-bold-trigger': { role: 'button', name: 'Bold' }, '#tooltip-plant-tabaway-bold-content': { role: 'tooltip', name: 'Bold' } },
  },
  {
    name: 'Tab moves focus on to the Italic button: the Bold tooltip hides and the Italic one shows',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-tabaway-italic-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#tooltip-plant-tabaway-bold-content').matches(':popover-open')) return 'the Bold tooltip is still shown'
      return root.querySelector('#tooltip-plant-tabaway-italic-content').matches(':popover-open') || 'the Italic tooltip is not shown'
    },
    ax: { '#tooltip-plant-tabaway-italic-trigger': { role: 'button', name: 'Italic' } },
  },
  {
    name: 'Escape hides the Italic tooltip, focus kept on the Italic button',
    keys: ['Escape'],
    expect: (root, h) => {
      const t = root.querySelector('#tooltip-plant-tabaway-italic-trigger')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (root.querySelector('#tooltip-plant-tabaway-italic-content').matches(':popover-open')) return 'the Italic tooltip is still shown'
      return !root.querySelector('#tooltip-plant-tabaway-bold-content').matches(':popover-open') || 'the Bold tooltip is shown'
    },
  },
]
