// Real-key steps for the password input. `setup` and each `expect` run in an isolated world of the page (its DOM,
// none of its script) with the part's example element and a copy of the check's helpers (`h`). Each function is sent
// alone, so it may not reach anything else in this file. An expect returns true or a reason. Keys go through the
// browser's own input pipeline, one key per entry, on a US layout. The check focuses the part's heading first; the
// first Tab lands on the first field, Password, which is empty and hidden.
//
// Read the eye's 20px square after focusing the toggle, when the password is shown, and after hiding it.
// The shown eye must add ink to the hidden eye's picture, and hiding the password must restore that picture.
const eyeBox = { selector: '#password-input-new-field [data-slot="password-input-toggle"]', size: 20 }

export const steps = [
  {
    name: 'Tab reaches the Password field, focus-visible',
    keys: ['Tab'],
    expect: (root, h) => {
      const t = root.querySelector('#password-input-new')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      return t.matches(':focus-visible') || 'not :focus-visible'
    },
    ax: { '#password-input-new': { name: 'Password' }, '#password-input-confirm': { name: 'Confirm password', invalid: true } },
  },
  {
    name: 'Typing into Password writes it, and it stays hidden',
    keys: ['f', 'a', 'k', 'e', '-', '1', '2', '3'],
    expect: (root, h) => {
      const t = root.querySelector('#password-input-new')
      if (document.activeElement !== t) return `focus is on ${h.describe(document.activeElement)}`
      if (t.value !== 'fake-123') return `value is ${JSON.stringify(t.value)}`
      return t.type === 'password' || `the field is type ${t.type}`
    },
  },
  {
    name: 'Tab moves on to its Show password button',
    keys: ['Tab'],
    ink: eyeBox,
    expect: (root, h, eye) => {
      const b = root.querySelector('#password-input-new-field [data-slot="password-input-toggle"]')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (!b.matches(':focus-visible')) return 'not :focus-visible'
      h.state.hiddenEye = eye
      return eye.some(Boolean) || 'the hidden eye draws no ink'
    },
    ax: { '#password-input-new-field [data-slot="password-input-toggle"]': { name: 'Show password' } },
  },
  {
    name: 'Space shows the typed text: the field turns to text, the button is pressed and keeps focus, and its eye is drawn unlike the hidden eye',
    keys: ['Space'],
    ink: eyeBox,
    expect: (root, h, eye) => {
      const t = root.querySelector('#password-input-new')
      const b = root.querySelector('#password-input-new-field [data-slot="password-input-toggle"]')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (t.type !== 'text') return `the field is type ${t.type}`
      if (t.value !== 'fake-123') return `value is ${JSON.stringify(t.value)}`
      if (b.getAttribute('aria-pressed') !== 'true') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      if (!h.state.hiddenEye) return 'no hidden eye was recorded'
      return eye.some((ink, i) => ink && !h.state.hiddenEye[i]) || 'the shown eye is drawn like the hidden eye'
    },
  },
  {
    name: 'Space again hides it: the field is a password field again, the button not pressed, and its eye is the hidden eye again',
    keys: ['Space'],
    ink: eyeBox,
    expect: (root, h, eye) => {
      const t = root.querySelector('#password-input-new')
      const b = root.querySelector('#password-input-new-field [data-slot="password-input-toggle"]')
      if (document.activeElement !== b) return `focus is on ${h.describe(document.activeElement)}`
      if (t.type !== 'password') return `the field is type ${t.type}`
      if (t.value !== 'fake-123') return `value is ${JSON.stringify(t.value)}`
      if (b.getAttribute('aria-pressed') !== 'false') return `aria-pressed is ${b.getAttribute('aria-pressed')}`
      const hidden = h.state.hiddenEye
      return (hidden?.length === eye.length && eye.every((ink, i) => ink === hidden[i])) || 'hiding the password did not restore the hidden eye'
    },
  },
]
