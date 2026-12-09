// The selftest's cases for placement in a style attribute (check/placement.mjs): UI SDK's own placement passes; any
// other property, a box property off a box, an anchor name no box hangs from, and a property held only while a box
// was open fail by name; on an element that holds a stage only UI SDK's scroll lock passes, on the root element or
// body while a dialog is open; and on a stage with no script any style attribute fails.
import { once } from 'node:events'
import { appendFileSync, cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { noscript, open } from './proofs.mjs'
import { readView } from './reading.mjs'
import { LOCK_VALUE, NO_DIALOG, NO_SCRIPT, NOT_A_BOX, NOT_ANCHORED, NOT_LOCK, NOT_PLACEMENT, NOT_VALUE, ON_ANCESTOR, OUT_OF_DOCUMENT, SCROLL_LOCK, SHADOW_ABOVE, SLOT_ORIENTATION, SLOT_VALUE, SLOTS, TRANSITION } from './placement.mjs'
import { all, edit, each, inDemo, lights } from './plants.mjs'
import { launch } from './acts.mjs'
import { installCensus, UNNAMED_CAN } from './layers.mjs'

// demo.mjs's lint refuses the word "style" spelled out: the plants spell it in two.
const S = "const S = 'sty' + 'le'"
const row = (d, html) => appendFileSync(join(d, 'example.html'), `<div data-demo-row>\n<span data-demo-label>Placement</span>\n${html}\n</div>\n`)
const json = (d, f) => edit(join(d, 'part.json'), (s) => JSON.stringify(f(JSON.parse(s)), null, 2))
/** Every word the part's run left: its lights, their fails, and why it failed. */
const said = (p) => JSON.stringify(p?.parts?.button ?? {})
const has = (s) => (p) => said(p).includes(JSON.stringify(s).slice(1, -1))
const STYLE_FAIL = /in a style attribute|carries a style attribute/

const SELECT = `<ui-select id="button-sel" default-value="beta">
  <ui-select-trigger><button id="button-sel-open" type="button" aria-label="Pick one"><ui-select-value></ui-select-value></button></ui-select-trigger>
  <ui-select-content><ui-select-item value="alpha">Alpha</ui-select-item><ui-select-item value="beta">Beta</ui-select-item></ui-select-content>
</ui-select>
<span id="button-empty">Empty</span>`
const SELECT_LAYER = { box: 'ui-select-content', open: { click: '#button-sel-open' }, close: { keys: ['Escape'] } }
// Two press steps after the part's own: a click opens the select, Escape closes it; the guard judges each.
const SELECT_STEPS = `
steps.push(
  { name: 'A click opens the select', click: '#button-sel-open', expect: (root) => root.querySelector('ui-select-content').matches(':popover-open') || 'the select is not open' },
  { name: 'Escape closes it', keys: ['Escape'], expect: (root) => !root.querySelector('ui-select-content').matches(':popover-open') || 'the select is still open' },
)
`

const DIALOG = `<ui-dialog id="button-dlg-ui">
  <ui-dialog-trigger><button id="button-dlg-open" type="button">Open dialog</button></ui-dialog-trigger>
  <ui-dialog-content hidden><ui-dialog-title>Details</ui-dialog-title><ui-dialog-close><button id="button-dlg-close" type="button">Close</button></ui-dialog-close></ui-dialog-content>
</ui-dialog>`
const DIALOG_LAYER = { box: 'ui-dialog-content', open: { click: '#button-dlg-open' }, close: { keys: ['Escape'] } }
const DIALOG_STEPS = `
steps.push(
  { name: 'A click opens the dialog', click: '#button-dlg-open', expect: (root) => root.querySelector('ui-dialog-content').matches(':popover-open, :modal') || 'the dialog is not open' },
  { name: 'Escape closes it', keys: ['Escape'], expect: (root) => !root.querySelector('ui-dialog-content').matches(':popover-open, :modal') || 'the dialog is still open' },
)
`
// On the elements that hold the stage, as the page loads, with no dialog open: one off the scroll lock on the root
// element, the scroll lock on body, and anything on the wrapper between body and the stage.
const ABOVE = [
  S,
  "document.documentElement.setAttribute(S, 'color: rgb(255, 0, 0)')",
  "document.body.setAttribute(S, 'overflow: hidden')",
  "root.parentElement.setAttribute(S, 'margin-top: 0px')",
  // Each write is cleared in the same task, after the stage changes name, loses its marker, or moves.
  "for (const id of ['renamed', 'unmarked', 'moved']) {",
  "  const wrapper = document.createElement('div'), stage = document.createElement('div')",
  "  wrapper.id = 'button-wrapper-' + id",
  "  stage.id = 'button-stage-' + id; stage.dataset.part = 'button'",
  "  root.after(wrapper); wrapper.append(stage)",
  "  const target = id === 'moved' ? wrapper : stage",
  "  target.setAttribute(S, 'color: red')",
  "  if (id === 'unmarked') stage.removeAttribute('data-part')",
  "  else stage.dataset.part = 'slider'",
  "  if (id === 'moved') wrapper.after(stage)",
  "  target.removeAttribute(S)",
  "}",
  "const wrapper = document.createElement('div')",
  "wrapper.id = 'button-prestyled-wrap'; root.before(wrapper)",
  "wrapper.setAttribute(S, 'color: red')",
  "wrapper.append(root)",
  "wrapper.after(root)",
  "wrapper.removeAttribute(S)",
  "const markedWrapper = document.createElement('div'), child = document.createElement('div')",
  "markedWrapper.id = 'button-marked-wrap'; markedWrapper.append(child); root.before(markedWrapper)",
  "markedWrapper.setAttribute(S, 'color: red')",
  "child.setAttribute('data-part', 'button')",
  "child.removeAttribute('data-part')",
  "markedWrapper.removeAttribute(S)",
].join('\n')

// The lock's order, in one task as the page loads: two dialog boxes open; the lock on the root element; one closes and
// the lock stays and grows while the other is open, then goes; body is given two values the lock never writes and
// then the lock, left there as the last box closes.
const TWO = `<div id="button-dlg-a" popover="manual" role="dialog">First</div>
<div id="button-dlg-b" popover="manual" role="dialog">Second</div>`
const ORDER = [
  S,
  "const a = root.querySelector('#button-dlg-a'), b = root.querySelector('#button-dlg-b'), h = document.documentElement, y = document.body",
  'a.showPopover(); b.showPopover()',
  "h.setAttribute(S, 'overflow: hidden; scroll-behavior: auto')",
  'b.hidePopover()',
  "h[S]['set' + 'Property']('scrollbar-gutter', 'stable')",
  "y.setAttribute(S, 'scroll-behavior: smooth; --scrollbar-width: 1em')",
  "y.setAttribute(S, 'overflow: hidden')",
  'h.removeAttribute(S)',
  'a.hidePopover()',
].join('\n')
const lock = (p) => SCROLL_LOCK.find((e) => e.property === p)

// Shadow roots above the stage, as the page loads: an open one attached first and the stage moved in after; a closed
// one declared in markup (no attachShadow); a closed one attached after the stage is already inside its host; an open
// one on the section that already holds the stage. Each slots the stage on.
const SLOT = "'<div><slot></slot></div>'"
const ABOVE_ROOTS = [
  S,
  "const sec = root.parentElement, one = document.createElement('div'), two = document.createElement('div')",
  "const made = document.createElement('div'); made.setHTMLUnsafe('<div id=\"button-sh3\"><template shadowrootmode=\"closed\"><b><slot></slot></b></template></div>'); const three = made.firstChild",
  "one.id = 'button-sh1'; two.id = 'button-sh2'; root.before(two); two.append(three); three.append(one)",
  `const r1 = one.attachShadow({ mode: 'open' }); r1.innerHTML = ${SLOT}; r1.firstChild[S].letterSpacing = '6px'; one.append(root)`,
  `const r2 = two.attachShadow({ mode: 'closed' }); r2.innerHTML = ${SLOT}; r2.firstChild[S].letterSpacing = '6px'`,
  `const r3 = sec.attachShadow({ mode: 'open' }); r3.innerHTML = ${SLOT}; r3.firstChild[S].letterSpacing = '6px'`,
].join('\n')
// The stage moved into an open shadow root, with nothing styled around it.
const INTO_ROOT = [
  "const host = document.createElement('div')",
  "host.id = 'button-sh4'; root.before(host); host.attachShadow({ mode: 'open' }).append(root)",
].join('\n')
const STAGE = 'div[data-part="button"]'
// The control: the stage moved into a new plain wrapper, no shadow root anywhere.
const PLAIN = "const w = document.createElement('div'); w.id = 'button-plain-wrap'; root.before(w); w.append(root)"
const ROOT_FAIL = /hosts a shadow root above a stage|outside the document itself|gave no answer on whether it hosts/

// Each written as the page loads; the last is written while its box is open and taken away as it closes, in one task,
// so no look ever finds it.
const RANGE_CASES = [
  'move-after', 'move-before', 'type-after', 'type-before', 'type-removed', 'type-restored',
  'track-detached', 'track-detached-popover', 'track-detached-other-slider', 'track-detached-other-slider-return-opaque',
  'slider-detached', 'slider-detached-opaque',
]
const WRITES = [
  S,
  "root.querySelector('#button-box').setAttribute(S, 'position: fixed; opacity: 0.5')",
  "root.querySelector('#button-placed').setAttribute(S, 'top: 4px')",
  "root.querySelector('#button-anchor').setAttribute(S, 'anchor-name: --nobody')",
  "{ const f = root.querySelector('#button-flash'); f.showPopover(); f[S]['set' + 'Property']('color', 'rgb(255, 0, 0)'); f.removeAttribute(S); f.hidePopover() }",
  "root.querySelector('#button-still').setAttribute(S, 'transition: none')",
  "root.querySelector('#button-fading').setAttribute(S, 'transition: opacity 1s')",
  "root.querySelector('#button-slowed').setAttribute(S, 'transition-duration: 0.2s')",
  // removeAttribute taken from another window's Element, after a write through el.style, in one task.
  "{ const t = root.querySelector('#button-framed'), f = document.createElement('iframe'); document.body.append(f); const rm = f.contentWindow.Element.prototype.removeAttribute; t[S]['set' + 'Property']('color', 'rgb(255, 0, 0)'); rm.call(t, S); f.remove() }",
  // The slider elements are plain markup here, so only the test writes these styles.
  `for (const id of ${JSON.stringify(RANGE_CASES)}) {`,
  "  const range = root.querySelector('#button-range-' + id)",
  "  const track = range.closest('ui-slider-track'), slider = track.parentElement",
  "  const parent = slider.parentElement",
  "  const otherSlider = id.startsWith('track-detached-other-slider')",
  "  const popover = id === 'track-detached-popover' || otherSlider ? root.querySelector('#button-flash') : null",
  "  if (id === 'move-before') root.append(track)",
  "  if (id.startsWith('track-detached')) track.remove()",
  "  popover?.showPopover()",
  "  if (otherSlider) document.createElement('ui-slider').append(track)",
  "  if (id.startsWith('slider-detached')) slider.remove()",
  "  if (id === 'type-before') range.type = 'text'",
  "  if (id === 'type-removed' || id === 'type-restored') range.removeAttribute('type')",
  "  range.setAttribute(S, id === 'slider-detached-opaque' ? 'opacity: 1' : 'opacity: 0')",
  "  if (id === 'type-restored') range.setAttribute('type', 'range')",
  "  range.removeAttribute(S)",
  "  if (id === 'move-after') root.append(track)",
  "  if (id === 'move-before' || id.startsWith('track-detached')) slider.append(track)",
  "  if (id === 'track-detached-other-slider-return-opaque') { range.setAttribute(S, 'opacity: 1'); range.removeAttribute(S) }",
  "  popover?.hidePopover()",
  "  if (id.startsWith('slider-detached')) parent.append(slider)",
  "  if (id === 'type-after') range.type = 'text'",
  "  if (id === 'type-before' || id === 'type-removed') range.type = 'range'",
  "}",
].join('\n')
const rangeFixture = (id) => `<ui-slider><ui-slider-track><ui-slider-thumb><ui-slider-thumb-input>
  <input id="button-range-${id}" type="range" tabindex="-1">
</ui-slider-thumb-input></ui-slider-thumb></ui-slider-track></ui-slider>`
const PLACED = `<div id="button-box" popover="manual">A box</div>
<span id="button-placed">Placed</span>
<span id="button-anchor">Anchored</span>
<div id="button-flash" popover="manual">Flash</div>
<span id="button-still">Still</span>
<div id="button-fading" popover="manual">Fading</div>
<div id="button-slowed" popover="manual">Slowed</div>
<span id="button-framed">Framed</span>
${RANGE_CASES.map(rangeFixture).join('\n')}`
const inputName = (id) => `input#button-range-${id} ""`
const rangeFail = (id) => has(NOT_PLACEMENT(inputName(id), 'opacity'))
const rangePass = (id) => (p) => !has(`${inputName(id)} was given `)(p) && !has(NO_SCRIPT(inputName(id)))(p)
const inputSlot = SLOTS.find((s) => s.at.endsWith('input[type="range"]'))
const opaqueRangeFail = (id) => has(SLOT_VALUE(inputName(id), 'opacity', '1', inputSlot.slot, inputSlot.writes.find((w) => w.property === 'opacity')))

const SHADOW_TRACK_CASES = ['slider', 'nested', 'append', 'before', 'light-hop', 'write-before', 'return-opaque', 'formerly-connected']
const DETACHED_DIALOG = `
for (const id of ['button-detached-shadow-dialog', 'button-late-shadow-dialog']) {
  const host = document.createElement('div')
  if (id === 'button-late-shadow-dialog') {
    document.body.append(host)
    host.remove()
  }
  const dialog = document.createElement('dialog')
  dialog.id = id
  host.attachShadow({ mode: 'open' }).append(dialog)
}
`
async function disconnectedShadowDialogs() {
  const browser = await launch()
  try {
    const context = await browser.newContext()
    const page = await context.newPage()
    const ref = await context.newPage()
    const census = await installCensus(page, [page, ref])
    await page.goto('data:text/html,' + encodeURIComponent('<!doctype html><main data-part="button"></main>'))
    await page.evaluate(async () => {
      const stage = document.querySelector('main')
      const addDialog = (parent, id) => {
        const dialog = document.createElement('dialog')
        dialog.id = id
        parent.append(dialog)
      }
      customElements.define('check-detach-parsed-host', class extends HTMLElement {
        connectedCallback() {
          this.remove()
          addDialog(this.shadowRoot, 'parsed-after-detach')
        }
      })
      stage.setHTMLUnsafe('<check-detach-parsed-host><template shadowrootmode="open"><dialog id="parsed-before-detach"></dialog></template></check-detach-parsed-host>')
      if (stage.querySelector('check-detach-parsed-host')) throw new Error('the parsed host did not detach during the parse')

      const offscreen = document.implementation.createHTMLDocument()
      let adopted
      customElements.define('check-adopt-parsed-host', class extends HTMLElement {
        connectedCallback() {
          if (this.hasAttribute('data-append')) offscreen.body.append(this)
          else offscreen.adoptNode(this)
          adopted = this
        }
      })
      for (const [id, attrs] of [['adopted', ''], ['appended', ' data-append']]) {
        adopted = null
        stage.setHTMLUnsafe('<check-adopt-parsed-host' + attrs + '><template shadowrootmode="open">' +
          '<dialog id="parsed-' + id + '"></dialog><div><template shadowrootmode="open">' +
          '<dialog id="parsed-' + id + '-nested"></dialog></template></div></template></check-adopt-parsed-host>')
        if (adopted?.ownerDocument !== offscreen || stage.firstElementChild) throw new Error('the parsed host was not adopted during the parse')
      }

      const parsed = document.createElement('div')
      parsed.setHTMLUnsafe('<div><template shadowrootmode="open"></template></div>'.repeat(4))
      const [sameTask, nextTask, connected, replayed] = parsed.children
      stage.append(sameTask, nextTask, connected, replayed)
      addDialog(connected.shadowRoot, 'while-connected')
      connected.remove()
      sameTask.remove()
      nextTask.remove()
      addDialog(sameTask.shadowRoot, 'detached-same-task')
      // These callbacks remove subtrees before the parsing call returns and the census scans live nodes.
      customElements.define('check-detach-host', class extends HTMLElement {
        connectedCallback() {
          this.getRootNode().host.remove()
        }
      })
      replayed.shadowRoot.setHTMLUnsafe('<dialog id="connected-before-delivery"><check-detach-host></check-detach-host></dialog>')
      customElements.define('check-detach-wrapper', class extends HTMLElement {
        connectedCallback() {
          const wrapper = this.parentElement
          wrapper.remove()
          addDialog(wrapper, 'detached-light-dom')
        }
      })
      stage.insertAdjacentHTML('beforeend', '<div><check-detach-wrapper></check-detach-wrapper></div>')
      await new Promise((resolve) => setTimeout(resolve, 0))
      addDialog(nextTask.shadowRoot, 'detached-next-task')
    })
    const found = await census({ name: 'button', json: {} })
    const want = ['while-connected', 'connected-before-delivery', 'parsed-before-detach',
      'parsed-adopted', 'parsed-adopted-nested', 'parsed-appended', 'parsed-appended-nested'].map((id) => UNNAMED_CAN(`dialog#${id} ""`))
    if (found.length === want.length && want.every((entry) => found.includes(entry))) return true
    console.log(`    expected ${JSON.stringify(want)}, found ${JSON.stringify(found)}`)
    return false
  } finally {
    await browser.close()
  }
}
const SHADOW_TRACKS = SHADOW_TRACK_CASES.map((id) => rangeFixture(`shadow-${id}`)).join('\n')
const SHADOW_MOVES = `
const flash = root.querySelector('#button-flash')
for (const id of ${JSON.stringify(SHADOW_TRACK_CASES)}) {
  const range = root.querySelector('#button-range-shadow-' + id)
  const track = range.closest('ui-slider-track'), slider = track.parentElement
  const write = (value) => { range.setAttribute(S, 'opacity: ' + value); range.removeAttribute(S) }
  const host = document.createElement('div')
  const wasConnected = id === 'formerly-connected'
  if (wasConnected) {
    root.after(host)
    host.remove()
  }
  let shadow = host.attachShadow({ mode: 'open' })
  if (id === 'nested') {
    const inner = document.createElement('div')
    shadow.append(inner)
    // The append reports the outer root or its host before the inner root exists.
    shadow = inner.attachShadow({ mode: 'open' })
  }
  shadow.innerHTML = '<ui-slider></ui-slider>'
  const otherSlider = shadow.firstElementChild
  if (wasConnected) {
    const stage = document.createElement('div')
    stage.id = 'button-detached-host-stage'
    stage.dataset.part = 'button'
    shadow.append(stage)

    const child = document.createElement('div')
    child.id = 'button-detached-host-marker'
    host.append(child)
    child.dataset.part = 'button'
  }
  track.remove()
  flash.showPopover()
  if (id === 'write-before') write(0)
  if (id === 'light-hop') {
    const lightChild = host.appendChild(document.createElement('div'))
    host.append(track)
    lightChild.append(track)
    write(0)
  }
  if (id === 'append') {
    const detachedStage = document.createElement('div')
    detachedStage.id = 'button-detached-shadow-stage'
    detachedStage.dataset.part = 'button'
    shadow.append(track, detachedStage)
  } else if (id === 'before') otherSlider.before(track)
  else otherSlider.append(track)
  write(wasConnected ? 1 : 0)
  slider.append(track)
  if (id === 'return-opaque') write(1)
  flash.hidePopover()
}`

const DETACHED_RANGES = ['wrapper', 'fake-stage', 'later-track', 'later-other-slider', 'later-wrapper']
const DETACHED_WRITES = `
const writeOpacity = (range, value) => {
  range.setAttribute(S, 'opacity: ' + value)
  range.removeAttribute(S)
}
const range = (id) => root.querySelector('#button-range-' + id)
const detachTrack = (input) => {
  const track = input.closest('ui-slider-track'), slider = track.parentElement
  track.remove()
  return { track, slider }
}

const host = document.createElement('div')
root.after(host)
host.remove()
host.attachShadow({ mode: 'open' }).innerHTML = '<div id="button-detached-html-stage" data-part="button"></div>'

const parsed = document.createElement('div')
parsed.setHTMLUnsafe('<div><template shadowrootmode="open"></template></div>')
const declaredHost = parsed.firstElementChild
root.after(declaredHost)
declaredHost.remove()
declaredHost.shadowRoot.setHTMLUnsafe('<div id="button-detached-unsafe-stage" data-part="button"></div>')

const wrapper = root.parentElement, parent = wrapper.parentElement, next = wrapper.nextSibling
wrapper.remove()
writeOpacity(range('wrapper'), 1)
parent.insertBefore(wrapper, next)

const fakeStage = document.createElement('div'), otherSlider = document.createElement('ui-slider')
fakeStage.dataset.part = 'button'
fakeStage.append(otherSlider)
const fakeInput = range('fake-stage'), fake = detachTrack(fakeInput)
otherSlider.append(fake.track)
fake.track.remove()
writeOpacity(fakeInput, 0)
fake.slider.append(fake.track)

const laterInput = range('later-track'), later = detachTrack(laterInput)
const movedInput = range('later-other-slider'), moved = detachTrack(movedInput)
wrapper.remove()
setTimeout(() => {
  writeOpacity(laterInput, 0)
  document.createElement('ui-slider').append(moved.track)
  writeOpacity(movedInput, 0)
  writeOpacity(range('later-wrapper'), 1)
  parent.insertBefore(wrapper, next)
  later.slider.append(later.track)
  moved.slider.append(moved.track)
}, 0)
`

const DETACHED_MUTATIONS = `
{
  const write = (el, text) => {
    el.setAttribute(S, text)
    el.removeAttribute(S)
  }

  const slider = root.querySelector('#button-detached-slider')
  slider.remove()
  write(slider.querySelector('ui-slider-thumb'), 'top: 50%')
  write(slider.querySelector('ui-slider-indicator'), 'width: 50%')
  root.append(slider)

  const movedInput = root.querySelector('#button-range-range-insert')
  const movedTrack = movedInput.closest('ui-slider-track')
  const originalSlider = movedTrack.parentElement
  movedTrack.remove()

  const parsed = document.createElement('div')
  parsed.setHTMLUnsafe('<div><template shadowrootmode="open"><span>Replace me</span></template></div>')
  const declaredHost = parsed.firstElementChild
  root.after(declaredHost)

  const fakeWrapper = document.createElement('div')
  fakeWrapper.id = 'button-detached-fake-wrapper'
  fakeWrapper.innerHTML = '<div id="button-detached-fake-stage" data-part="button"></div>'
  write(fakeWrapper, 'color: red')

  const outer = document.createElement('div')
  outer.id = 'button-detached-outer'
  outer.innerHTML = ${JSON.stringify(`<section id="button-detached-inner"><div data-part="button">
    ${rangeFixture('double-removal')}
    <div id="button-detached-new-host"></div>
  </div></section>`)}
  const inner = outer.firstElementChild
  document.body.append(outer)
  queueMicrotask(() => {
    outer.remove()
    write(outer, 'color: red')
    setTimeout(() => {
      write(inner, 'color: red')
      inner.remove()
      setTimeout(() => {
        write(inner.querySelector('#button-range-double-removal'), 'opacity: 1')

        const host = inner.querySelector('#button-detached-new-host')
        const shadow = host.attachShadow({ mode: 'open' })
        const span = document.createElement('span')
        span.id = 'button-detached-shadow-write'
        shadow.append(span)
        write(span, 'color: red')
        shadow.innerHTML = '<span id="button-detached-shadow-html" ' + S + '="color:red"></span>'
        shadow.innerHTML = ''
        shadow.setHTMLUnsafe('<div><template shadowrootmode="open"><span id="button-detached-nested-write"></span></template></div>')
        write(shadow.firstElementChild.shadowRoot.firstElementChild, 'color: red')
        shadow.innerHTML = ''

        declaredHost.remove()
        declaredHost.shadowRoot.firstElementChild.outerHTML = '<div id="button-detached-replacement" data-part="button"></div>'

        const destination = document.createElement('ui-slider')
        const selection = document.createRange()
        selection.selectNodeContents(destination)
        selection.insertNode(movedTrack)
        write(movedInput, 'opacity: 0')
        originalSlider.append(movedTrack)

        const prepainted = document.createElement('div')
        prepainted.id = 'button-detached-prepainted-wrapper'
        prepainted.setAttribute(S, 'color: red')
        prepainted.append(inner)
        prepainted.removeAttribute(S)
        outer.append(inner)
        document.body.append(outer)
      }, 0)
    }, 0)
  })
}
`

const DETACHED_MUTATION_FIXTURES = `${rangeFixture('range-insert')}
<ui-slider id="button-detached-slider" data-orientation="vertical"><ui-slider-track>
  <ui-slider-thumb id="button-detached-thumb"></ui-slider-thumb>
  <ui-slider-indicator id="button-detached-indicator"></ui-slider-indicator>
</ui-slider-track></ui-slider>`

const colorFail = (id, tag = 'span') => has(NOT_PLACEMENT(`${tag}#button-${id} ""`, 'color'))
const parsedHost = (id) => JSON.stringify(`<div><template shadowrootmode="open"><span id="button-${id}"></span></template></div>`)
const transientWrite = `
const write = (el, value) => {
  el.setAttribute(S, value)
  el.removeAttribute(S)
}
`
const extractTrack = `
const extract = (id) => {
  const input = root.querySelector('#button-range-' + id)
  const track = input.closest('ui-slider-track')
  const slider = track.parentElement
  const selection = document.createRange()
  selection.selectNode(track)
  return { input, track, slider, fragment: selection.extractContents() }
}
`

const SHADOW_ADOPTION_WRITES = `
const container = root.querySelector('#button-shadow-container')
container.setHTMLUnsafe(${parsedHost('connected-html')})
write(container.firstElementChild.shadowRoot.firstElementChild, 'color: red')

const shadow = container.attachShadow({ mode: 'open' })
shadow.setHTMLUnsafe(${parsedHost('connected-shadow-html')})
write(shadow.firstElementChild.shadowRoot.firstElementChild, 'color: red')

const connectedHost = Document.parseHTMLUnsafe(${parsedHost('parsed-connected')}).body.firstElementChild
root.append(connectedHost)
write(connectedHost.shadowRoot.firstElementChild, 'color: red')

const detachedHost = Document.parseHTMLUnsafe(${parsedHost('parsed-detached')}).body.firstElementChild
const parent = root.parentElement, next = root.nextSibling
root.remove()
root.append(detachedHost)
write(detachedHost.shadowRoot.firstElementChild, 'color: red')
parent.insertBefore(root, next)
`

const OFFSCREEN_STAGE_WRITES = `
const off = document.implementation.createHTMLDocument()
for (const id of ['adopted-loose', 'adopted-in-body']) {
  root.insertAdjacentHTML('afterend', '<div id="button-' + id + '" data-part="button"></div>')
  const stage = document.getElementById('button-' + id)
  setTimeout(() => {
    off.adoptNode(stage)
    if (id === 'adopted-in-body') off.body.append(stage)
    setTimeout(() => {
      write(stage, 'color: red')
      root.after(stage)
    }, 0)
  }, 0)
}
`

const EXTRACTED_TRACK_WRITES = `
${extractTrack}
const now = extract('extract-now')
write(now.input, 'opacity: 0')
now.slider.append(now.fragment)

const later = extract('extract-later')
const removed = extract('extract-removed')
setTimeout(() => {
  write(later.input, 'opacity: 0')
  later.slider.append(later.fragment)
  removed.track.remove()
  setTimeout(() => {
    write(removed.input, 'opacity: 0')
    removed.slider.append(removed.track)
  }, 0)
}, 0)
`

const EXTRACTED_TRACK_MOVES = `
${extractTrack}
const movedFragment = extract('extract-moved-fragment')
const movedTrack = extract('extract-moved-track')
setTimeout(() => {
  document.createElement('ui-slider').append(movedFragment.fragment)
  write(movedFragment.input, 'opacity: 1')
  const shadow = document.createElement('div').attachShadow({ mode: 'open' })
  shadow.append(movedTrack.track)
  write(movedTrack.input, 'opacity: 0')
  movedFragment.slider.append(movedFragment.track)
  movedTrack.slider.append(movedTrack.track)
}, 0)
`

const SHADOW_CALLBACK_STYLES = `
{
  const actions = {
    'style-property'(el) {
      el[S].color = 'red'
      el[S].color = ''
    },
    'style-setter'(el) {
      el[S] = 'color: red'
      el[S] = ''
    },
    'style-attribute'(el) {
      el.setAttribute(S, 'color: red')
      el.removeAttribute(S)
    },
    'attr-value'(el) {
      const attr = el.getAttributeNode(S)
      attr.value = 'color: red'
      attr.value = ''
    },
    'cssom-attr-value'(el) {
      const attr = el.getAttributeNode(S)
      el[S].color = 'red'
      attr.value = ''
    },
    'remove-prestyled'(el) {
      el.remove()
    },
    'clear-prestyled'(el) {
      el.getRootNode().innerHTML = ''
    },
  }
  customElements.define('check-shadow-style', class extends HTMLElement {
    connectedCallback() {
      actions[this.dataset.action](this.previousElementSibling)
    }
  })
  class RemoveOption extends HTMLElement {
    connectedCallback() {
      if (!(this instanceof RemoveOption)) throw new Error('the custom element lost its prototype')
      this.previousElementSibling.options.remove(0)
    }
  }
  const removeOption = RemoveOption.prototype.connectedCallback
  customElements.define('check-shadow-option', RemoveOption)
  if (customElements.get('check-shadow-option') !== RemoveOption ||
      RemoveOption.prototype.connectedCallback !== removeOption ||
      !(new RemoveOption() instanceof RemoveOption)) throw new Error('the custom element definition changed')
  const frozenActions = {
    'frozen-attr-value': (el) => { el.getAttributeNodeNS(null, S).value = '' },
    'frozen-cssom-clear': (el) => { el[S].color = '' },
    'frozen-attributes': (el) => { el.attributes.getNamedItem(S).value = '' },
    'frozen-options-remove': (el) => el.options.remove(0),
    'frozen-select-length': (el) => { el.length = 0 },
    'frozen-detach-host': (el) => el.getRootNode().host.remove(),
  }
  class FrozenElement extends HTMLElement {
    connectedCallback() {
      if (!(this instanceof FrozenElement)) throw new Error('the custom element lost its frozen prototype')
      const action = this.dataset.action
      if (action === 'frozen-select-index-query' || action === 'frozen-select-index-traversal') {
        const el = action === 'frozen-select-index-query'
          ? this.querySelector('select')
          : this.previousElementSibling.firstElementChild
        el[0] = null
        if (el.length) throw new Error('the callback left an option in place')
        return
      }
      const el = this.previousElementSibling
      if (action) frozenActions[action](el)
      else el.options[0] = null
    }
  }
  Object.freeze(FrozenElement.prototype)
  customElements.define('check-shadow-frozen-option', FrozenElement)
  class FrozenFormLookup extends HTMLElement {
    connectedCallback() {
      const pick = this.closest('form').elements.namedItem('pick')
      pick[0] = null
      if (pick.length) throw new Error('the callback left an option in place')
    }
  }
  Object.freeze(FrozenFormLookup.prototype)
  customElements.define('check-shadow-frozen-form', FrozenFormLookup)
  if (customElements.get('check-shadow-frozen-form') !== FrozenFormLookup ||
      !(new FrozenFormLookup() instanceof FrozenFormLookup)) throw new Error('the frozen form lookup definition changed')
  class FrozenSelect extends HTMLSelectElement {
    constructor() {
      super()
      if (!this.isConnected) throw new Error('the constructor ran before connection')
      this[0] = null
    }
  }
  Object.freeze(FrozenSelect.prototype)
  customElements.define('check-shadow-frozen-select', FrozenSelect, { extends: 'select' })
  customElements.define('check-shadow-indexed-option', class extends HTMLElement {
    connectedCallback() {
      this.previousElementSibling.options[0] = null
    }
  })
  customElements.define('check-shadow-constructor', class extends HTMLElement {
    constructor() {
      super()
      const map = this['attribute' + 'StyleMap']
      map.set('color', 'red')
      map.delete('color')
    }
  })
  customElements.define('check-shadow-read', class extends HTMLElement {
    constructor() {
      super()
      this.shadowRoot.firstElementChild.options[0] = null
    }
  })
  customElements.define('check-internals-read', class extends HTMLElement {
    constructor() {
      super()
      const [indexed, removed] = this.attachInternals().shadowRoot.children
      indexed.options[0] = null
      removed.options.remove(0)
      if (indexed.length || removed.length) throw new Error('the constructor left an option in place')
    }
  })
  const stage = document.createElement('div')
  root.append(stage)
  // Parse each root separately so a callback cannot inherit a watch started by an earlier callback in the same parse.
  for (const id of Object.keys(actions)) {
    const paint = id.endsWith('prestyled') ? S + '="color: red"' : id.endsWith('attr-value') ? S + '=""' : ''
    stage.setHTMLUnsafe('<div><template shadowrootmode="open"><span id="button-' + id + '" ' + paint +
      '></span><check-shadow-style data-action="' + id + '"></check-shadow-style></template></div>')
  }
  for (const tag of ['check-shadow-option', 'check-shadow-frozen-option', 'check-shadow-indexed-option']) {
    stage.setHTMLUnsafe('<div><template shadowrootmode="open"><select><option id="button-' + tag + '" ' + S +
      '="color:red"></option></select><' + tag + '></' + tag + '></template></div>')
  }
  for (const id of Object.keys(frozenActions)) {
    const attrs = ' id="button-' + id + '" ' + S + '="color:red"'
    const target = id === 'frozen-options-remove' || id === 'frozen-select-length'
      ? '<select><option' + attrs + '></option></select>'
      : '<span' + attrs + '></span>'
    stage.setHTMLUnsafe('<div><template shadowrootmode="open">' + target +
      '<check-shadow-frozen-option data-action="' + id + '"></check-shadow-frozen-option></template></div>')
  }
  const indexedSelect = (id) => '<select><option id="button-' + id + '" ' + S + '="color:red"></option></select>'
  const declared = (html) => '<template shadowrootmode="open">' + html + '</template>'
  const formLookup = (id) => '<select name="pick"><option id="button-' + id + '" ' + S +
    '="color:red"></option></select><check-shadow-frozen-form></check-shadow-frozen-form>'
  stage.setHTMLUnsafe('<div>' + declared('<form>' + formLookup('frozen-form-in-root') + '</form>') + '</div>')
  const host = document.createElement('div')
  stage.append(host)
  host.setHTMLUnsafe(declared('<form>' + formLookup('frozen-form-direct') + '</form>'))
  if (host.shadowRoot) {
    if (host.shadowRoot.querySelector('option')) throw new Error('the direct callback left an option in place')
  } else {
    // Chromium can keep a declaration at the fragment's top level as an ordinary inert template.
    if (!host.firstElementChild.content.querySelector('option')) throw new Error('the direct template lost its option')
    host.setHTMLUnsafe('<div>' + declared('<form>' + formLookup('frozen-form-direct') + '</form>') + '</div>')
  }
  const receiver = host.shadowRoot ?? host.attachShadow({ mode: 'open' })
  receiver.setHTMLUnsafe('<div>' + declared('<form>' + formLookup('frozen-form-shadow-receiver') + '</form>') + '</div>')
  const selectInRoot = '<div>' + declared('<select is="check-shadow-frozen-select">' +
    '<option id="button-frozen-select-constructor" ' + S + '="color:red"></option></select>') + '</div>'
  stage.setHTMLUnsafe('<div>' + declared(selectInRoot) + '</div>')
  const nestedRoot = stage.firstElementChild.shadowRoot.firstElementChild.shadowRoot
  if (nestedRoot.querySelector('option')) throw new Error('the constructor left an option in place')
  stage.setHTMLUnsafe('<div><template shadowrootmode="open"><check-shadow-frozen-option data-action="frozen-select-index-query">' +
    indexedSelect('frozen-select-index-query') + '</check-shadow-frozen-option></template></div>')
  stage.setHTMLUnsafe('<div><template shadowrootmode="open"><div>' + indexedSelect('frozen-select-index-traversal') +
    '</div><check-shadow-frozen-option data-action="frozen-select-index-traversal"></check-shadow-frozen-option></template></div>')
  stage.setHTMLUnsafe('<div><template shadowrootmode="open">' +
    '<check-shadow-constructor id="button-constructor-map"></check-shadow-constructor></template></div>')
  stage.setHTMLUnsafe('<check-shadow-read><template shadowrootmode="open"><select><option id="button-constructor-option" ' +
    S + '="color:red"></option></select></template></check-shadow-read>')
  stage.setHTMLUnsafe('<check-internals-read><template shadowrootmode="open">' +
    ['indexed', 'removed'].map((id) => '<select><option id="button-internals-' + id + '" ' + S +
      '="color:red"></option></select>').join('') + '</template></check-internals-read>')

  const registered = customElements.get('check-shadow-frozen-option') === FrozenElement
  let constructed = false
  try {
    constructed = new FrozenElement() instanceof FrozenElement
  } catch {}
  if (!registered || !constructed) reportError(new Error('frozen element registration: get=' + registered + ', new=' + constructed))
}
`

async function reportOnlyHTMLParity(page, ref) {
  const server = createServer((_req, res) => {
    res.writeHead(200, {
      'Content-Type': 'text/html',
      'Content-Security-Policy': "frame-src 'none'; trusted-types default",
      'Content-Security-Policy-Report-Only': "require-trusted-types-for 'script'",
    })
    res.end('<!doctype html><main data-part="button"></main>')
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  try {
    const url = `http://127.0.0.1:${server.address().port}/`
    const probe = async () => {
      const host = document.querySelector('main').appendChild(document.createElement('div'))
      const target = host.attachShadow({ mode: 'open', customElementRegistry: null })
      const samples = []
      const delivered = new Promise((resolve) => {
        document.addEventListener('securitypolicyviolation', ({ disposition, effectiveDirective, sample }) => {
          if (disposition === 'report' && effectiveDirective === 'require-trusted-types-for' &&
              sample.startsWith('Element innerHTML|')) resolve()
          else samples.push(sample)
        })
      })
      target.setHTMLUnsafe('<b>no policy</b>')
      trustedTypes.createPolicy('default', {
        createHTML: (html) => html.includes('null') ? null : undefined,
      })
      target.setHTMLUnsafe('<b>null</b>')
      target.setHTMLUnsafe('<b>undefined</b>')
      // This last violation runs in the same event queue as the ones being counted.
      document.createElement('div').innerHTML = '<b>done</b>'
      let timeout
      try {
        await Promise.race([
          delivered,
          new Promise((_resolve, reject) => {
            timeout = setTimeout(() => reject(new Error('report-only violation did not arrive')), 1000)
          }),
        ])
      } finally {
        clearTimeout(timeout)
      }
      return { samples, contents: target.innerHTML }
    }
    await page.goto(url)
    await ref.goto(url)
    const native = await ref.evaluate(probe)
    const watched = await page.evaluate(probe)
    const counts = ['no policy', 'null', 'undefined'].map((input) => native.samples.filter((sample) => sample.endsWith(`<b>${input}</b>`)).length)
    if (counts.every((count) => count === 1) && JSON.stringify(native) === JSON.stringify(watched)) return true
    console.log(`    report-only HTML policy: native ${JSON.stringify(native)}, watched ${JSON.stringify(watched)}`)
    return false
  } finally {
    await new Promise((resolve) => server.close(resolve))
  }
}

async function fragmentContextParity(page, ref, census, url) {
  await page.goto(url)
  await ref.goto(url)
  const probe = () => {
    const stage = document.querySelector('main')
    const outer = stage.appendChild(document.createElement('form'))
    const moveReceiver = (id, from, to, scoped = false) => {
      const receiver = from.appendChild(document.createElement('div'))
      const target = scoped ? receiver.attachShadow({ mode: 'open', customElementRegistry: null }) : receiver
      let reads = 0
      target.setHTMLUnsafe('<form id="' + id + '" style="color:red"><span>Kept</span></form>', {
        get sanitizer() {
          reads++
          to.appendChild(receiver)
          return undefined
        },
      })
      return { contents: target.innerHTML, reads }
    }
    const outOfForm = moveReceiver('fragment-form-out', outer, stage)
    const intoForm = moveReceiver('fragment-form-in', stage, outer)
    const scopedIntoForm = moveReceiver('fragment-scoped-form-in', stage, outer, true)

    const annotation = stage.appendChild(document.createElementNS('http://www.w3.org/1998/Math/MathML', 'annotation-xml'))
    annotation.setAttribute('encoding', 'application/xml')
    annotation.setHTMLUnsafe('<mark>Annotation</mark>', {
      get sanitizer() {
        annotation.setAttribute('encoding', 'text/html')
        return undefined
      },
    })

    const sanitizerProbe = (id, member, config) => {
      const sanitizer = new Sanitizer(config)
      const host = stage.appendChild(document.createElement('div'))
      const target = host.attachShadow({ mode: 'open', customElementRegistry: null })
      let reads = 0
      let failure = null
      Object.defineProperty(Object.prototype, member, {
        configurable: true,
        get() {
          reads++
          throw new Error('inherited ' + member)
        },
      })
      try {
        target.setHTMLUnsafe('<span id="' + id + '" style="color:red">Kept</span><i>Removed</i>', { sanitizer })
      } catch (error) {
        failure = error.message
      } finally {
        delete Object.prototype[member]
      }
      return { contents: target.innerHTML, reads, failure }
    }
    const inheritedElements = sanitizerProbe('fragment-sanitizer-elements', 'elements', { removeElements: ['i'] })
    const inheritedAttributes = sanitizerProbe('fragment-sanitizer-attributes', 'attributes', {
      elements: ['span', 'form'], attributes: ['id', 'style'],
    })
    const inheritedRemoveAttributes = sanitizerProbe('fragment-sanitizer-remove-attributes', 'removeAttributes', {
      elements: [{ name: 'span', attributes: ['id', 'style'] }], removeAttributes: [],
    })
    return {
      outOfForm, intoForm, scopedIntoForm, annotationChild: annotation.firstElementChild.namespaceURI,
      inheritedElements, inheritedAttributes, inheritedRemoveAttributes,
    }
  }
  const native = await ref.evaluate(probe)
  const watched = await page.evaluate(probe)
  const styles = (await census.placement('button')).filter((finding) => finding.includes('#fragment-')).sort()
  const kept = { contents: '<span>Kept</span>', reads: 1 }
  const cleanSanitizer = (id) => ({ contents: '<span id="' + id + '" style="color:red">Kept</span>', reads: 0, failure: null })
  const expected = {
    outOfForm: { contents: '<form id="fragment-form-out" style="color:red"><span>Kept</span></form>', reads: 1 },
    intoForm: kept,
    scopedIntoForm: kept,
    annotationChild: 'http://www.w3.org/1999/xhtml',
    inheritedElements: cleanSanitizer('fragment-sanitizer-elements'),
    inheritedAttributes: cleanSanitizer('fragment-sanitizer-attributes'),
    inheritedRemoveAttributes: cleanSanitizer('fragment-sanitizer-remove-attributes'),
  }
  const expectedStyles = [
    NOT_PLACEMENT('form#fragment-form-out "Kept"', 'color'),
    ...['elements', 'attributes', 'remove-attributes'].map((suffix) => NOT_PLACEMENT('span#fragment-sanitizer-' + suffix + ' "Kept"', 'color')),
  ].sort()
  let ok = true
  for (const key of Object.keys(expected)) {
    if (JSON.stringify(native[key]) === JSON.stringify(expected[key]) &&
        JSON.stringify(watched[key]) === JSON.stringify(native[key])) continue
    console.log(`    ${key}: expected ${JSON.stringify(expected[key])}, native ${JSON.stringify(native[key])}, watched ${JSON.stringify(watched[key])}`)
    ok = false
  }
  if (JSON.stringify(styles) !== JSON.stringify(expectedStyles)) {
    console.log(`    fragment style findings: expected ${JSON.stringify(expectedStyles)}, found ${JSON.stringify(styles)}`)
    ok = false
  }
  return ok
}

async function setHTMLUnsafeParity() {
  const browser = await launch()
  try {
    const context = await browser.newContext()
    const page = await context.newPage()
    const ref = await context.newPage()
    const census = await installCensus(page, [page, ref])
    const url = 'data:text/html,' + encodeURIComponent(
      '<!doctype html><main data-part="button"></main><section data-part="slider"></section>',
    )
    await page.goto(url)
    await ref.goto(url)
    const probe = () => {
      const stage = document.querySelector('main')
      const calls = []
      class FrozenClass extends HTMLElement {
        constructor() {
          super()
          calls.push(['constructor', this.isConnected])
        }
        connectedCallback() {
          calls.push(['connected', this.isConnected])
          this.closest('form').elements.namedItem('pick')[0] = null
        }
      }
      Object.freeze(FrozenClass.prototype)
      customElements.define('x-frozen', FrozenClass)
      if (customElements.get('x-frozen') !== FrozenClass || !(new FrozenClass() instanceof FrozenClass)) {
        throw new Error('the frozen definition changed')
      }
      const children = '<select name="pick"><option style="color:red"></option></select><x-frozen></x-frozen>'
      const declared = (html) => '<template shadowrootmode="open">' + html + '</template>'
      const formRoot = '<form>' + declared(children) + '</form>'
      const rootForm = declared('<form>' + children + '</form>')
      // Compare both Studio fragments in the same Chromium, including hosts that cannot attach a root.
      const out = []
      for (const [tag, html] of [['main', formRoot], ['main', rootForm], ['div', formRoot], ['div', rootForm]]) {
        const receiver = stage.appendChild(document.createElement(tag))
        receiver.setHTMLUnsafe(html)
        out.push([receiver.innerHTML, receiver.shadowRoot?.innerHTML])
      }
      const template = stage.appendChild(document.createElement('template'))
      template.setHTMLUnsafe('<div>' + rootForm + '</div>')
      out.push(template.innerHTML)
      const form = stage.appendChild(document.createElement('form'))
      const host = form.appendChild(document.createElement('div'))
      const shadow = host.attachShadow({ mode: 'open' })
      const invalidArguments = []
      for (const target of [host, shadow]) {
        target.setHTMLUnsafe('<form id="inner"><input name="pick"></form>')
        out.push(target.innerHTML)
        for (const args of [[], [Symbol()], ['<p></p>', { sanitizer: 'unknown' }],
          ['<p></p>', { sanitizer: { elements: [], removeElements: [] } }],
          ['<p></p>', { sanitizer: { removeElements: [{ name: Symbol() }] } }]]) {
          try {
            target.setHTMLUnsafe(...args)
            invalidArguments.push('accepted an invalid argument')
          } catch (error) {
            invalidArguments.push([error.name, error.message, target.innerHTML])
          }
        }
      }
      const sanitizerError = new TypeError()
      let messageReads = 0
      Object.defineProperty(sanitizerError, 'message', {
        get() {
          messageReads++
          throw new Error('the message accessor ran')
        },
      })
      let sameSanitizerError = false
      try {
        shadow.setHTMLUnsafe('<p></p>', {
          sanitizer: { get removeElements() { throw sanitizerError } },
        })
      } catch (error) {
        sameSanitizerError = error === sanitizerError
      }
      for (const [ns, tag, html] of [
        ['http://www.w3.org/2000/svg', 'svg', '<circle/><foreignObject><div></div></foreignObject>'],
        ['http://www.w3.org/1998/Math/MathML', 'math', '<mi>x</mi><annotation-xml encoding="text/html"><div></div></annotation-xml>'],
      ]) {
        const receiver = stage.appendChild(document.createElementNS(ns, tag))
        receiver.setHTMLUnsafe(html)
        out.push([...receiver.querySelectorAll('*')].map((el) => [el.localName, el.namespaceURI]))
      }
      const annotationChildren = [
        [], [null, 'application/xml'], [null, 'text/html'], [null, 'APPLICATION/XHTML+XML'], ['urn:placement-test', 'text/html'],
      ].map(([ns, encoding]) => {
        const receiver = stage.appendChild(document.createElementNS('http://www.w3.org/1998/Math/MathML', 'annotation-xml'))
        if (encoding !== undefined) receiver.setAttributeNS(ns, 'encoding', encoding)
        receiver.setHTMLUnsafe('<mark>Annotation</mark>')
        return [ns, encoding, receiver.firstElementChild.namespaceURI]
      })
      const parseOnce = (target, id) => {
        const reads = []
        const html = {
          toString() {
            reads.push('markup')
            return '<div>' + declared('<dialog id="' + id + '-' + reads.length + '"><span></span></dialog>') + '</div>'
          },
        }
        const options = Object.create({
          get runScripts() {
            reads.push('runScripts')
            return false
          },
          get sanitizer() {
            reads.push('sanitizer')
            return {
              get removeElements() {
                reads.push('removeElements')
                const name = reads.length === 4 ? 'span' : 'dialog'
                return (function* () {
                  reads.push('iterate removeElements')
                  yield { get name() { reads.push('element name'); return name } }
                })()
              },
            }
          },
        })
        target.setHTMLUnsafe(html, options)
        return { reads, contents: target.firstElementChild.shadowRoot.innerHTML }
      }
      const inertArguments = parseOnce(stage.appendChild(document.createElement('div')), 'inert-arguments')
      const hasScopedRegistry = !!CustomElementRegistry.prototype.initialize
      const trusted = trustedTypes.createPolicy('placement-test', { createHTML: (html) => html }).createHTML('<em>Trusted</em>')
      Object.defineProperty(trusted, 'toString', { value() { throw new Error('TrustedHTML was coerced') } })
      const trustedReceiver = stage.appendChild(document.createElement('div'))
      trustedReceiver.setHTMLUnsafe(trusted)
      const trustedContents = [trustedReceiver.innerHTML]
      let scopedArguments, indexedSanitizer, coercedSanitizer
      const clearedOptions = []
      if (hasScopedRegistry) {
        const registry = new CustomElementRegistry()
        const scopedHost = stage.appendChild(document.createElement('div'))
        const scoped = scopedHost.attachShadow({ mode: 'open', customElementRegistry: registry })
        class ScopedElement extends HTMLElement {
          constructor() {
            super()
            calls.push(['scoped constructor', this.isConnected])
          }
        }
        registry.define('x-scoped', ScopedElement)
        scoped.setHTMLUnsafe('<x-scoped></x-scoped><div>' + declared('<dialog id="scoped-parsed"></dialog>') + '</div>')
        out.push(scoped.firstElementChild instanceof ScopedElement)

        const sanitizer = new Sanitizer({ removeElements: [] })
        class ClearOptions extends HTMLElement {
          connectedCallback() {
            sanitizer.removeElement('option')
            // The indexed setters remove both styled options before a watched DOM read can see them.
            const select = document.evaluate('descendant::select', this, null, XPathResult.FIRST_ORDERED_NODE_TYPE).singleNodeValue
            const count = select.length
            select[0] = null
            select[0] = null
            clearedOptions.push([count, select.length])
          }
        }
        Object.freeze(ClearOptions.prototype)
        customElements.define('x-clear-options', ClearOptions)
        const optionsMarkup = (prefix) => '<div>' + declared('<x-clear-options><select>' +
          ['first', 'second'].map((id) => '<option id="' + prefix + '-' + id + '" style="color:red"></option>').join('') +
          '</select></x-clear-options>') + '</div>'
        scoped.setHTMLUnsafe(optionsMarkup('scoped'), { sanitizer })
        scopedArguments = parseOnce(scoped, 'scoped-arguments')
        const html = '<span>Removed</span><b>Kept</b>'
        let iteratorCalls = 0
        const removeElements = ['span']
        removeElements[Symbol.iterator] = function* () {
          iteratorCalls++
          yield 'dialog'
        }
        scoped.setHTMLUnsafe(html, { sanitizer: { removeElements } })
        indexedSanitizer = { contents: scoped.innerHTML, iteratorCalls }
        let nameConversions = 0
        const name = { toString: () => ++nameConversions === 1 ? 'span' : 'dialog' }
        scoped.setHTMLUnsafe(html, { sanitizer: { removeElements: [{ name }] } })
        coercedSanitizer = { contents: scoped.innerHTML, nameConversions }
        scoped.setHTMLUnsafe(trusted)
        trustedContents.push(scoped.innerHTML)
        scoped.setHTMLUnsafe(optionsMarkup('reparented'), {
          get sanitizer() {
            document.querySelector('[data-part="slider"]').appendChild(scopedHost)
            return undefined
          },
        })
      }
      let unusedPolicyCalls = 0
      trustedTypes.createPolicy('default', { createHTML: () => { unusedPolicyCalls++; return '' } })
      trustedReceiver.setHTMLUnsafe('<em>Plain</em>')
      return {
        out, calls, invalidArguments, sameSanitizerError, messageReads, hasScopedRegistry, annotationChildren,
        inertArguments, scopedArguments, clearedOptions,
        indexedSanitizer, coercedSanitizer, trustedContents, unusedPolicyCalls, plainContents: trustedReceiver.innerHTML,
      }
    }
    const errors = []
    page.on('pageerror', (error) => errors.push(error.message))
    const native = await ref.evaluate(probe)
    const watched = await page.evaluate(probe)
    let ok = true
    for (const key of Object.keys(native)) {
      if (JSON.stringify(native[key]) === JSON.stringify(watched[key])) continue
      console.log(`    ${key}: native ${JSON.stringify(native[key])}, watched ${JSON.stringify(watched[key])}`)
      ok = false
    }
    if (!watched.sameSanitizerError || watched.messageReads !== 0) ok = false
    const found = await census({ name: 'button', json: {} })
    const dialogs = ['inert-arguments-1', ...(watched.hasScopedRegistry ? ['scoped-parsed', 'scoped-arguments-1'] : [])]
    const want = dialogs.map((id) => UNNAMED_CAN('dialog#' + id + ' ""'))
    if (JSON.stringify(found.toSorted()) !== JSON.stringify(want.toSorted())) {
      console.log(`    expected ${JSON.stringify(want)}, found ${JSON.stringify(found)}`)
      ok = false
    }
    if (watched.hasScopedRegistry) {
      const buttonStyles = await census.placement('button')
      const wantStyles = ['first', 'second'].map((id) => NOT_PLACEMENT('option#scoped-' + id + ' ""', 'color'))
      if (JSON.stringify(watched.clearedOptions) !== '[[2,0],[2,0]]' || !wantStyles.every((s) => buttonStyles.includes(s))) {
        console.log(`    expected both options before each removal and ${JSON.stringify(wantStyles)}, found ${JSON.stringify(buttonStyles)}`)
        ok = false
      }
      const sliderStyles = await census.placement('slider')
      const movedStyles = ['first', 'second'].map((id) => NOT_PLACEMENT('option#reparented-' + id + ' ""', 'color'))
      if (!movedStyles.every((s) => sliderStyles.includes(s) && !buttonStyles.includes(s))) {
        console.log(`    expected ${JSON.stringify(movedStyles)} on slider, found slider ${JSON.stringify(sliderStyles)}, button ${JSON.stringify(buttonStyles)}`)
        ok = false
      }
    }
    if (!await fragmentContextParity(page, ref, census, url)) ok = false
    const trustedURL = 'data:text/html,' + encodeURIComponent(
      '<!doctype html><meta http-equiv="Content-Security-Policy" content="require-trusted-types-for \'script\'">' +
      '<main data-part="button"></main><section data-part="slider"></section>',
    )
    await page.goto(trustedURL)
    await ref.goto(trustedURL)
    const defaultPolicyProbe = () => {
      const stage = document.querySelector('main')
      const host = stage.appendChild(document.createElement('div'))
      const target = host.attachShadow({ mode: 'open', customElementRegistry: null })
      const failure = (html) => {
        try {
          target.setHTMLUnsafe(html)
          return 'accepted'
        } catch (error) {
          return [error.name, error.message]
        }
      }
      const noPolicy = failure('no policy')
      const calls = []
      let conversions = 0
      const thrown = new Error('default policy threw')
      const outer = stage.appendChild(document.createElement('form'))
      const receiver = outer.appendChild(document.createElement('div'))
      const scopedHost = stage.appendChild(document.createElement('div'))
      const scoped = scopedHost.attachShadow({ mode: 'open', customElementRegistry: null })
      const nested = stage.appendChild(document.createElement('div'))
      trustedTypes.createPolicy('default', {
        createHTML(input, type, sink) {
          'use strict'
          calls.push([input, type, sink, this === undefined])
          if (input === 'null') return null
          if (input === 'undefined') return undefined
          if (input === 'throw') throw thrown
          if (input === 'move out of form') {
            stage.appendChild(receiver)
            return '<form id="default-policy-form" style="color:red">Kept</form>'
          }
          if (input === 'move scoped host into form') {
            outer.appendChild(scopedHost)
            return '<form id="default-policy-scoped-form" style="color:red">Kept</form>'
          }
          if (input === 'nested noscript fragment') return '<noscript><b>Nested</b></noscript>'
          if (input === 'noscript fragment') {
            nested.setHTMLUnsafe('nested noscript fragment')
            return '<noscript><div id="policy-noscript-hidden" style="color:red"></div></noscript>' +
              '<span id="policy-noscript-visible" style="color:blue"></span>'
          }
          document.querySelector('[data-part="slider"]').appendChild(host)
          return {
            toString() {
              return '<div><template shadowrootmode="open"><span id="default-policy-' + ++conversions +
                '" style="color:red"></span></template></div>'
            },
          }
        },
      })
      target.setHTMLUnsafe('counted markup')
      const parsed = target.firstElementChild.shadowRoot.innerHTML
      receiver.setHTMLUnsafe('move out of form')
      let scopedOptionReads = 0
      scoped.setHTMLUnsafe('move scoped host into form', {
        get sanitizer() {
          scopedOptionReads++
          receiver.appendChild(scopedHost)
          return undefined
        },
      })
      const noscriptHost = stage.appendChild(document.createElement('div'))
      const noscriptRoot = noscriptHost.attachShadow({ mode: 'open', customElementRegistry: null })
      noscriptHost.setHTMLUnsafe('noscript fragment')
      noscriptRoot.setHTMLUnsafe('noscript fragment')
      const noscriptChildren = [noscriptHost, noscriptRoot].map((target) => target.firstElementChild.childElementCount)
      return {
        parsed, conversions, formContents: receiver.innerHTML, scopedContents: scoped.innerHTML, scopedOptionReads, noPolicy,
        noscriptChildren, nested: nested.firstElementChild.textContent,
        nullResult: failure('null'), undefinedResult: failure('undefined'), thrown: failure('throw'), calls,
      }
    }
    const nativePolicy = await ref.evaluate(defaultPolicyProbe)
    const watchedPolicy = await page.evaluate(defaultPolicyProbe)
    const buttonPolicyStyles = (await census.placement('button')).filter((finding) => finding.includes('span#default-policy-'))
    const sliderPolicyStyles = (await census.placement('slider')).filter((finding) => finding.includes('span#default-policy-'))
    const expectedStyle = NOT_PLACEMENT('span#default-policy-1 ""', 'color')
    if (JSON.stringify(nativePolicy) !== JSON.stringify(watchedPolicy) ||
        watchedPolicy.calls.filter(([input]) => input === 'counted markup').length !== 1 ||
        buttonPolicyStyles.length || sliderPolicyStyles.length !== 1 || sliderPolicyStyles[0] !== expectedStyle) {
      console.log(`    default HTML policy: native ${JSON.stringify(nativePolicy)}, watched ${JSON.stringify(watchedPolicy)}, slider ${JSON.stringify(sliderPolicyStyles)}, button ${JSON.stringify(buttonPolicyStyles)}`)
      ok = false
    }
    const formStyle = NOT_PLACEMENT('form#default-policy-form "Kept"', 'color')
    const formStyles = (await census.placement('button')).filter((finding) => finding.includes('form#default-policy-'))
    if (nativePolicy.formContents !== '<form id="default-policy-form" style="color:red">Kept</form>' ||
        nativePolicy.scopedContents !== 'Kept' || watchedPolicy.scopedOptionReads !== 1 ||
        watchedPolicy.calls.filter(([input]) => input === 'move out of form').length !== 1 ||
        watchedPolicy.calls.filter(([input]) => input === 'move scoped host into form').length !== 1 ||
        JSON.stringify(formStyles) !== JSON.stringify([formStyle])) {
      console.log(`    default HTML policy form: native ${JSON.stringify(nativePolicy.formContents)}, watched ${JSON.stringify(watchedPolicy.formContents)}, findings ${JSON.stringify(formStyles)}`)
      ok = false
    }
    const noscriptStyles = (await census.placement('button')).filter((finding) => finding.includes('#policy-noscript-'))
    if (JSON.stringify(watchedPolicy.noscriptChildren) !== '[0,0]' || watchedPolicy.nested !== '<b>Nested</b>' ||
        watchedPolicy.calls.filter(([input]) => input === 'noscript fragment').length !== 2 ||
        watchedPolicy.calls.filter(([input]) => input === 'nested noscript fragment').length !== 2 ||
        JSON.stringify(noscriptStyles) !== JSON.stringify([NOT_PLACEMENT('span#policy-noscript-visible ""', 'color')])) {
      console.log(`    default HTML policy noscript: native ${JSON.stringify(nativePolicy.noscriptChildren)}, watched ${JSON.stringify(watchedPolicy.noscriptChildren)}, findings ${JSON.stringify(noscriptStyles)}`)
      ok = false
    }
    if (!await reportOnlyHTMLParity(page, ref)) ok = false
    for (const check of [
      foreignFormParity, quirksFragmentParity, noscriptFragmentParity, namedPolicyNoscriptParity,
      (page, ref, census) => namedPolicyNoscriptParity(page, ref, census, 'head'),
      (page, ref, census) => namedPolicyNoscriptParity(page, ref, census, 'body'),
      scriptedFragmentMutationParity, largeFragmentParity,
      shadowDisabledFragmentParity, colonFragmentParity,
      namedPolicyColonFragmentParity, unusualAttributeSnapshotParity, namedSnapshotBoxParity,
    ]) {
      if (!await check(page, ref, census)) ok = false
    }
    if (errors.length) {
      console.log(`    page errors: ${JSON.stringify(errors)}`)
      ok = false
    }
    // This probe compares upgrade errors with the native page.
    if (!await emptyOptionsShadowDisabledParity(page, ref, census)) ok = false
    return ok
  } finally {
    await browser.close()
  }
}

async function fragmentParity(page, ref, census, name, probe, expected, expectedStyles, prefix = '<!doctype html>', arg) {
  const url = 'data:text/html,' + encodeURIComponent(prefix + '<main data-part="button"></main>')
  await Promise.all([ref.goto(url), page.goto(url)])
  const native = await ref.evaluate(probe, arg)
  const watched = await page.evaluate(probe, arg)
  const styles = (await census.placement('button')).sort()
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
  if (same(native, expected) && same(watched, native) && same(styles, expectedStyles.toSorted())) return true
  console.log(`    ${name}: expected ${JSON.stringify(expected)}, native ${JSON.stringify(native)}, watched ${JSON.stringify(watched)}`)
  console.log(`    expected style findings ${JSON.stringify(expectedStyles)}, found ${JSON.stringify(styles)}`)
  return false
}

function shadowDisabledFragmentParity(page, ref, census) {
  const inert = { noShadow: true, template: 'open', color: 'red' }
  return fragmentParity(page, ref, census, 'declarative markup on a shadow-disabled custom element', () => {
    class NoShadow extends HTMLElement {
      static disabledFeatures = ['shadow']
    }
    customElements.define('x-no-shadow', NoShadow)
    NoShadow.disabledFeatures = []
    const stage = document.querySelector('main')
    const markup = '<template shadowrootmode="open"><span style="color:red">Inert</span></template>'
    const inspect = (host) => ({
      noShadow: host.shadowRoot === null,
      template: host.firstElementChild?.getAttribute('shadowrootmode'),
      color: host.firstElementChild?.content?.firstElementChild?.style.color,
    })
    const inspectReceiver = (prefix) => {
      const host = stage.appendChild(document.createElement('x-no-shadow'))
      host.setHTMLUnsafe(markup + prefix)
      return inspect(host)
    }
    const inspectDescendant = (prefix) => {
      const container = stage.appendChild(document.createElement('div'))
      container.setHTMLUnsafe(prefix + '<x-no-shadow>' + markup + '</x-no-shadow>')
      return inspect(container.querySelector('x-no-shadow'))
    }
    const uses = [inspectReceiver(''), inspectReceiver('<noscript></noscript>'),
      inspectDescendant(''), inspectDescendant('<noscript></noscript>')]

    class BuiltInNoShadow extends HTMLDivElement {
      static disabledFeatures = ['shadow']
    }
    customElements.define('x-no-shadow-div', BuiltInNoShadow, { extends: 'div' })
    const container = stage.appendChild(document.createElement('div'))
    container.setHTMLUnsafe('<div is="x-no-shadow-div">' + markup + '</div>')
    uses.push(inspect(container.firstElementChild))

    const registry = new CustomElementRegistry()
    let reads = 0
    class ScopedNoShadow extends HTMLElement {
      static get disabledFeatures() {
        reads++
        return ['shadow']
      }
    }
    Object.freeze(ScopedNoShadow)
    registry.define('x-scoped-no-shadow', ScopedNoShadow)
    registry.define('x-no-shadow', class extends HTMLElement {})
    const scope = stage.appendChild(document.createElement('div')).attachShadow({ mode: 'open', customElementRegistry: registry })
    scope.setHTMLUnsafe('<x-scoped-no-shadow>' + markup + '</x-scoped-no-shadow>' +
      '<x-no-shadow><template shadowrootmode="open"><span id="scoped-shadow-allowed" style="color:red">Visible</span>' +
      '</template></x-no-shadow>')
    return { uses, reads, scoped: inspect(scope.firstElementChild), allowed: scope.lastElementChild.shadowRoot?.textContent }
  }, {
    uses: Array(5).fill(inert), reads: 1, scoped: inert, allowed: 'Visible',
  }, [NOT_PLACEMENT('span#scoped-shadow-allowed "Visible"', 'color')])
}

async function emptyOptionsShadowDisabledParity(page, ref, census) {
  const probe = (scoped) => {
    const stage = document.querySelector('main')
    const registry = scoped ? new CustomElementRegistry() : customElements
    registry.define('x-no-shadow', class extends HTMLElement {
      static disabledFeatures = ['shadow']
    })
    const errors = []
    window.addEventListener('error', (event) => errors.push(event.message))
    const target = scoped ? stage.attachShadow({ mode: 'open', customElementRegistry: registry }) : stage
    target.setHTMLUnsafe('<x-no-shadow><template shadowrootmode="open">' +
      '<span id="inert-with-options" style="color:red">Inert</span></template></x-no-shadow>', {})
    const host = target.firstElementChild
    const content = host.shadowRoot ?? host.firstElementChild?.content
    return [host.shadowRoot === null, content?.firstElementChild?.style.color, errors]
  }
  const url = 'data:text/html,<!doctype html><main data-part="button"></main>'
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
  let ok = true
  for (const scoped of [false, true]) {
    await Promise.all([ref.goto(url), page.goto(url)])
    const native = await ref.evaluate(probe, scoped)
    const watched = await page.evaluate(probe, scoped)
    // Chromium 153 defaults the dictionary's sanitizer to an empty config.
    const expectedStyles = native[0] ? [] : [NOT_PLACEMENT('span#inert-with-options "Inert"', 'color')]
    const styles = await census.placement('button')
    if (native[1] === 'red' && same(watched, native) && same(styles, expectedStyles)) continue
    console.log(`    empty options with a ${scoped ? 'scoped' : 'global'} shadow-disabled definition: native ${JSON.stringify(native)}, watched ${JSON.stringify(watched)}, placement ${JSON.stringify(styles)}`)
    ok = false
  }
  return ok
}

async function colonFragmentParity(page, ref, census) {
  const url = 'data:text/html,<!doctype html><main data-part="button"><xml:note></xml:note></main>'
  await Promise.all([ref.goto(url), page.goto(url)])
  const probe = () => {
    const stage = document.querySelector('main')
    const note = stage.firstElementChild
    const container = stage.appendChild(document.createElement('div'))
    return [[note, 'colon-context'], [container, 'colon-snapshot']].map(([target, id]) => {
      try {
        target.setHTMLUnsafe('<noscript></noscript><div><template shadowrootmode="open">' +
          '<xml:note id="' + id + '" style="color:red" popover="manual">Note</xml:note></template></div>')
        const child = target.lastElementChild.shadowRoot.firstElementChild
        return [target.namespaceURI, target.localName, child.namespaceURI, child.localName]
      } catch (error) {
        return error.name
      }
    })
  }
  const native = await ref.evaluate(probe)
  const watched = await page.evaluate(probe)
  const part = { name: 'button', json: {} }
  const results = await Promise.allSettled([census(part), census.placement('button')])
  const [boxes, styles] = results.map(({ value, reason }) => value?.sort() ?? reason.message)
  const ns = 'http://www.w3.org/1999/xhtml'
  const expected = [[ns, 'xml:note', ns, 'xml:note'], [ns, 'div', ns, 'xml:note']]
  const notes = ['xml:note#colon-context "Note"', 'xml:note#colon-snapshot "Note"']
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
  if (!same(native, expected) || !same(watched, native) || !same(boxes, notes.map(UNNAMED_CAN)) ||
      !same(styles, notes.map((note) => NOT_PLACEMENT(note, 'color')))) {
    console.log(`    HTML colon names: native ${JSON.stringify(native)}, watched ${JSON.stringify(watched)}, census ${JSON.stringify(boxes)}, placement ${JSON.stringify(styles)}`)
    return false
  }

  // Give the census one invalid replay node and verify that the next read can proceed.
  const cdp = await page.context().newCDPSession(page)
  let contextId
  cdp.on('Runtime.executionContextCreated', ({ context }) => {
    if (context.name === 'barkui-census') contextId = context.id
  })
  await cdp.send('Runtime.enable')
  await page.evaluate(() => document.querySelector('main').setHTMLUnsafe(
    '<noscript></noscript><div><template shadowrootmode="open"></template></div>',
  ))
  const { result } = await cdp.send('Runtime.evaluate', {
    contextId, returnByValue: true,
    expression: `(() => {
      const [[id]] = __barkPendingParses()
      try {
        __barkReadParse(id, [[0, "http://www.w3.org/1999/xhtml", "note", [], "xml"]])
      } catch (error) {
        return [error.name, __barkPendingParses().length]
      }
    })()`,
  })
  if (same(result.value, ['NamespaceError', 0]) && !(await census(part)).length) return true
  console.log(`    failed snapshot replay: ${JSON.stringify(result.value)}`)
  return false
}

async function namedPolicyColonFragmentParity(page, ref, census) {
  const csp = '<meta http-equiv="Content-Security-Policy" content="require-trusted-types-for \'script\'; trusted-types placement-test">'
  const probe = () => {
    const target = document.querySelector('main').appendChild(document.createElement('xml:note'))
    const policy = trustedTypes.createPolicy('placement-test', { createHTML: (html) => html })
    try {
      target.setHTMLUnsafe(policy.createHTML('<div><template shadowrootmode="open">' +
        '<span id="policy-colon" style="color:red" popover="manual">Note</span></template></div>'))
      return [target.localName, target.firstElementChild.shadowRoot.firstElementChild.textContent]
    } catch (error) {
      return error.name
    }
  }
  const at = 'span#policy-colon "Note"'
  const parsed = await fragmentParity(page, ref, census, 'colon context with a named HTML policy', probe,
    ['xml:note', 'Note'], [NOT_PLACEMENT(at, 'color')], '<!doctype html>' + csp)
  const boxes = await census({ name: 'button', json: {} })
  const found = JSON.stringify(boxes) === JSON.stringify([UNNAMED_CAN(at)])
  if (!found) console.log(`    colon context layer findings: ${JSON.stringify(boxes)}`)
  return parsed && found
}

async function unusualAttributeSnapshotParity(page, ref, census) {
  try {
    return await fragmentParity(page, ref, census, 'tokenizer-only attribute name in a shadow snapshot', () => {
      const stage = document.querySelector('main')
      stage.setHTMLUnsafe('<noscript></noscript><div><template shadowrootmode="open">' +
        '<span =marker id="odd-attribute" style="color:red">Styled</span></template></div>')
      const span = stage.lastElementChild.shadowRoot.firstElementChild
      return [span.getAttribute('=marker'), span.style.color]
    }, ['', 'red'], [NOT_PLACEMENT('span#odd-attribute "Styled"', 'color')])
  } catch (error) {
    console.log(`    tokenizer-only attribute name in a shadow snapshot: ${error.message}`)
    return false
  }
}

async function namedSnapshotBoxParity(page, ref, census) {
  // The callback moves the box alone or inside a parsed wrapper: the stage-scoped selector names it either way.
  const probe = ([move, box]) => {
    const stage = document.querySelector('main')
    customElements.define('x-move-menu', class extends HTMLElement {
      connectedCallback() {
        stage.append(this.shadowRoot.querySelector(move))
      }
    })
    stage.setHTMLUnsafe('<noscript></noscript><x-move-menu><template shadowrootmode="open">' +
      '<div class="wrapper"><div class="menu" data-menu popover="manual">Menu</div></div></template></x-move-menu>')
    return stage.querySelector(box)?.textContent
  }
  let ok = true
  for (const [move, box] of [['.menu', ':scope > .menu[data-menu]'], ['.wrapper', ':scope > .wrapper > .menu[data-menu]']]) {
    const what = `a named popover moved from a parsed shadow root by ${move}`
    const moved = await fragmentParity(page, ref, census, what, probe, 'Menu', [], undefined, [move, box])
    const boxes = await census({ name: 'button', json: { layers: [{ box }] } })
    if (boxes.length) console.log(`    ${what}: named box findings ${JSON.stringify(boxes)}`)
    if (!moved || boxes.length) ok = false
  }
  return ok
}

function foreignFormParity(page, ref, census) {
  return fragmentParity(page, ref, census, 'HTML form ancestry through SVG and MathML', () => {
    const stage = document.querySelector('main')
    const form = stage.appendChild(document.createElement('form'))
    const insertForm = (target, id) => {
      target.setHTMLUnsafe('<form id="' + id + '" style="color:red"><b style="color:blue">Kept</b></form>')
      return target.innerHTML
    }
    const results = [insertForm(form, 'fragment-form-self')]
    for (const [ns, outer, bridge] of [
      ['http://www.w3.org/2000/svg', 'svg', 'foreignObject'],
      ['http://www.w3.org/1998/Math/MathML', 'math', 'annotation-xml'],
    ]) {
      const foreignRoot = form.appendChild(document.createElementNS(ns, outer))
      const foreignForm = foreignRoot.appendChild(document.createElementNS(ns, 'form'))
      const integrationPoint = foreignForm.appendChild(document.createElementNS(ns, bridge))
      if (outer === 'math') integrationPoint.setAttribute('encoding', 'text/html')
      const host = integrationPoint.appendChild(document.createElement('div'))
      results.push(insertForm(host, 'fragment-' + outer + '-form'))
      const shadow = host.attachShadow({ mode: 'open', customElementRegistry: null })
      results.push(insertForm(shadow, 'fragment-' + outer + '-replay'))
    }
    return results
  }, Array(5).fill('<b style="color:blue">Kept</b>'), [NOT_PLACEMENT('b "Kept"', 'color')])
}

function quirksFragmentParity(page, ref, census) {
  return fragmentParity(page, ref, census, 'quirks-mode table inside a paragraph', () => {
    const stage = document.querySelector('main')
    const host = stage.appendChild(document.createElement('div'))
    const shadow = host.attachShadow({ mode: 'open', customElementRegistry: null })
    const contents = [host, shadow].map((target) => {
      target.setHTMLUnsafe('<noscript><b>Text</b></noscript>' +
        '<p>Before<table id="quirks-table" style="color:red"><tr><td>Cell</td></tr></table>After')
      return target.innerHTML
    })
    return { mode: document.compatMode, contents }
  }, {
    mode: 'BackCompat',
    contents: Array(2).fill('<noscript><b>Text</b></noscript>' +
      '<p>Before<table id="quirks-table" style="color:red"><tbody><tr><td>Cell</td></tr></tbody></table>After</p>'),
  }, [NOT_PLACEMENT('table#quirks-table "Cell"', 'color')], '')
}

function noscriptFragmentParity(page, ref, census) {
  return fragmentParity(page, ref, census, 'noscript markup on a page with scripting', () => {
    const stage = document.querySelector('main')
    const host = stage.appendChild(document.createElement('div'))
    const shadow = host.attachShadow({ mode: 'open', customElementRegistry: null })
    const calls = []
    customElements.define('x-noscript-test', class extends HTMLElement {
      constructor() {
        super()
        calls.push(this.isConnected)
      }
    })
    let reads = 0
    Object.defineProperty(Object.prototype, 'delegatesFocus', { configurable: true, get() { reads++; return true } })
    try {
      const contents = [host, shadow].map((target) => {
        const markup = '<div id="noscript-hidden" style="color:red"><x-noscript-test></x-noscript-test></div>'
        target.setHTMLUnsafe('<noscript>' + markup + '</noscript><span id="noscript-visible" style="color:blue">Visible</span>' +
          '<x-noscript-test></x-noscript-test>')
        const noscript = target.firstElementChild
        return { text: noscript.textContent === markup, children: noscript.childElementCount }
      })
      return { contents, calls, reads }
    } finally {
      delete Object.prototype.delegatesFocus
    }
  }, {
    contents: Array(2).fill({ text: true, children: 0 }),
    calls: [true],
    reads: 0,
  }, [NOT_PLACEMENT('span#noscript-visible "Visible"', 'color')])
}

function namedPolicyNoscriptParity(page, ref, census, clear) {
  const title = 'noscript with a named HTML policy'
  return fragmentParity(
    page, ref, census, clear ? `${title} after clearing ${clear}` : title, (clear) => {
      const stage = document.querySelector('main')
      if (clear === 'head') document.head.replaceChildren()
      if (clear === 'body') {
        document.body.replaceChildren()
        document.body.appendChild(stage)
      }
      const host = stage.appendChild(document.createElement('div'))
      const target = host.attachShadow({ mode: 'open', customElementRegistry: null })
      const calls = []
      let constructors = 0
      class ClearOption extends HTMLElement {
        constructor() {
          super()
          constructors++
        }
        connectedCallback() {
          const select = document.evaluate('descendant::select', this, null, XPathResult.FIRST_ORDERED_NODE_TYPE).singleNodeValue
          const before = select.length
          select[0] = null
          calls.push([before, select.length])
        }
      }
      Object.freeze(ClearOption.prototype)
      customElements.define('x-clear-named-option', ClearOption)
      const text = '<span style="color:blue">Hidden</span>'
      const policy = trustedTypes.createPolicy('placement-test', { createHTML: (html) => html })
      target.setHTMLUnsafe(policy.createHTML('<noscript>' + text + '</noscript><div><template shadowrootmode="open">' +
        '<x-clear-named-option><select><option id="named-policy-option" style="color:red"></option></select>' +
        '</x-clear-named-option></template></div>'))
      return { mode: document.compatMode, text: target.firstElementChild.textContent, constructors, calls }
    }, {
      mode: 'CSS1Compat',
      text: '<span style="color:blue">Hidden</span>',
      constructors: 1,
      calls: [[1, 0]],
    }, [NOT_PLACEMENT('option#named-policy-option ""', 'color')],
    '<!doctype html><meta http-equiv="Content-Security-Policy" content="require-trusted-types-for \'script\'; trusted-types placement-test">',
    clear,
  )
}

function scriptedFragmentMutationParity(page, ref, census) {
  return fragmentParity(
    page, ref, census, 'noscript parse head and mutation records', () => {
      const head = () => [document.head.children.length, document.head.matches(':empty')]
      const initialHead = window.initialHead
      const target = document.querySelector('main').appendChild(document.createElement('div'))
      const observers = [document, document.documentElement, document.head, document.body].map((root) => {
        const observer = new MutationObserver(() => {})
        observer.observe(root, { childList: true, subtree: true })
        return observer
      })
      const markup = '<b>Text</b>'
      target.setHTMLUnsafe('<noscript>' + markup + '</noscript>')
      const records = observers.map((observer) => {
        const result = observer.takeRecords().map(({ target: changed, addedNodes, removedNodes }) =>
          [changed === target ? 'receiver' : changed.nodeName, addedNodes.length, removedNodes.length])
        observer.disconnect()
        return result
      })
      return { initialHead, finalHead: head(), text: target.firstElementChild.textContent, records }
    }, {
      initialHead: [0, true], finalHead: [0, true], text: '<b>Text</b>',
      records: [[['receiver', 1, 0]], [['receiver', 1, 0]], [], [['receiver', 1, 0]]],
    }, [],
    '<!doctype html><head></head><body><script>' +
      'window.initialHead = [document.head.children.length, document.head.matches(":empty")]</script>',
  )
}

async function subframeShadowReading() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch()
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true })
    const part = built.parts.find((x) => x.name === 'button')
    const page = await open({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] })
    const helperCount = await page.evaluate(async () => {
      const frame = document.createElement('iframe')
      frame.id = 'check-subframe'
      frame.srcdoc = '<!doctype html><body></body>'
      const loaded = new Promise((resolve) => frame.addEventListener('load', resolve, { once: true }))
      document.body.appendChild(frame)
      await loaded
      return frame.contentDocument.querySelectorAll('barkui-snapshot').length
    })
    const read = () => readView(page, part).then(() => null, (error) => error.message)
    const clean = await read()
    await page.evaluate(() => {
      const doc = document.getElementById('check-subframe').contentDocument
      const host = doc.body.appendChild(doc.createElement('barkui-snapshot'))
      host.id = 'page-owned-root'
      host.attachShadow({ mode: 'closed' })
    })
    const withRoot = await read()
    const held = helperCount === 0 && clean === null &&
      withRoot === 'the check could not read (not a fault of the part): unread: shadow root at barkui-snapshot#page-owned-root'
    if (!held) console.log(`    subframe helpers: ${helperCount}, first reading: ${clean}, reading with a page root: ${withRoot}`)
    return held
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

function largeFragmentParity(page, ref, census) {
  return fragmentParity(page, ref, census, 'a fragment with 150001 siblings', () => {
    const stage = document.querySelector('main')
    const host = stage.appendChild(document.createElement('div'))
    const markup = '<i></i>'.repeat(150_000) + '<b id="large-fragment-last" style="color:red">Last</b>'
    try {
      host.setHTMLUnsafe(markup)
      return { count: host.childNodes.length, sameMarkup: host.innerHTML === markup }
    } catch (error) {
      return { error: error.name }
    }
  }, { count: 150_001, sameMarkup: true }, [NOT_PLACEMENT('b#large-fragment-last "Last"', 'color')])
}

/** The no-script stage with a box holding a listed property and a span holding an empty attribute: example.html may
    carry neither (the build refuses style=), so they are written into the built page. */
async function noScriptStage() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    row(join(dir, 'button'), '<div id="button-box" popover="manual">A box</div>\n<span id="button-plain">Plain</span>')
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true })
    const html = readFileSync(built.file, 'utf8')
    const planted = html.replace('id="button-box"', 'id="button-box" style="position: fixed"').replace('id="button-plain"', 'id="button-plain" style=""')
    if (planted === html || !planted.includes('style=""')) return console.log('    the plant did not apply'), false
    writeFileSync(built.file, planted)
    const part = built.parts.find((x) => x.name === 'button')
    const l = await noscript({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] }, part)
    const want = [NO_SCRIPT('div#button-box "A box"'), NO_SCRIPT('span#button-plain "Plain"')]
    const held = !l.pass && l.detail === want[0] && want.every((w) => l.fails?.includes(w))
    if (!held) console.log(`    the no-script light: ${JSON.stringify(l)}`)
    return held
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

export const PLACEMENT_CASES = [
  {
    name: 'placement: a UI SDK select opened by a click and closed by Escape writes only placement, and an empty style attribute holds nothing; both pass',
    only: ['pressed'],
    layers: true,
    green: true,
    plant: all(
      (d) => row(d, SELECT),
      (d) => json(d, (j) => ({ ...j, imports: [...j.imports, 'select'], layers: [SELECT_LAYER] })),
      (d) => inDemo(d, `${S}\nroot.querySelector('#button-empty').setAttribute(S, '')\n${DETACHED_DIALOG}`),
      (d) => appendFileSync(join(d, 'press.mjs'), SELECT_STEPS),
    ),
    expect: each({
      'every press step passed, the select opened and closed among them': (p) => lights(p).pressed?.pass === true && (p?.parts?.button?.steps ?? []).length > 0,
      "no fail names a style attribute: the select's trigger, its box, or the empty one": (p) => !STYLE_FAIL.test(said(p)),
      'a dialog in a detached shadow root stays out of the top-layer census': (p) => !said(p).includes('button-detached-shadow-dialog'),
      'a dialog in a shadow root attached after its host left stays out of the census': (p) => !said(p).includes('button-late-shadow-dialog'),
      'a declarative shadow root contributes dialogs added while its host is connected': disconnectedShadowDialogs,
    }),
  },
  {
    name: 'placement: what is not placement fails by name: an unlisted property beside a listed one, a box property off a box, an anchor name no box hangs from, a property held only while a box was open, a transition other than none on a box or none off one, and a value removed by a method from another window',
    only: ['pressed'],
    plant: all(
      (d) => row(d, `${PLACED}\n${SHADOW_TRACKS}\n${DETACHED_RANGES.map(rangeFixture).join('\n')}\n${DETACHED_MUTATION_FIXTURES}`),
      (d) => row(d, ['extract-now', 'extract-later', 'extract-removed'].map(rangeFixture).join('\n')),
      (d) => inDemo(d, `${WRITES}\n{\n${transientWrite}\n${EXTRACTED_TRACK_WRITES}\n}\n${SHADOW_MOVES}\n${DETACHED_WRITES}\n${DETACHED_MUTATIONS}`),
    ),
    expect: each({
      'opacity beside position on a box fails by opacity, and position passes': (p) => has(NOT_PLACEMENT('div#button-box "A box"', 'opacity'))(p) && !/div#button-box \\"A box\\" was given position/.test(said(p)),
      'top on an element that cannot open in the top layer fails by name': has(NOT_A_BOX('span#button-placed "Placed"', 'top')),
      'anchor-name on an element no box anchors to fails by name': has(NOT_ANCHORED('span#button-anchor "Anchored"', '--nobody')),
      'color written while a box is open and taken away as it closes fails by name': has(NOT_PLACEMENT('div#button-flash "Flash"', 'color')),
      'transition: none on an element that is not a box fails by name': has(NOT_A_BOX('span#button-still "Still"', 'transition-duration')),
      'a transition other than none on a box fails by name, with its value': has(NOT_VALUE('div#button-fading "Fading"', 'transition-duration', '1s', TRANSITION)),
      'one transition longhand that is not none (a duration) on a box fails by name': has(NOT_VALUE('div#button-slowed "Slowed"', 'transition-duration', '0.2s', TRANSITION)),
      "removeAttribute taken from a frame's window after an el.style write: the value is still seen": has(NOT_PLACEMENT('span#button-framed "Framed"', 'color')),
      'opacity on the range input before its track leaves the slider passes': rangePass('move-after'),
      'opacity on the range input while its track is outside the slider fails': rangeFail('move-before'),
      'opacity on the range input before its type changes passes': rangePass('type-after'),
      'opacity while the input has a different type fails': rangeFail('type-before'),
      'opacity written and cleared while the input has no type fails': rangeFail('type-removed'),
      'opacity written while the input has no type fails even if its type is restored before clearing': rangeFail('type-restored'),
      'opacity written and cleared while the track is detached from the slider fails': rangeFail('track-detached'),
      'opacity on a detached track fails after an unrelated popover opens before the write': rangeFail('track-detached-popover'),
      'opacity on a track that moves to a detached slider outside the stage after an unrelated popover opens passes': rangePass('track-detached-other-slider'),
      'opacity: 1 fails with its value after the track returns from the other slider': opaqueRangeFail('track-detached-other-slider-return-opaque'),
      'opacity: 0 on the range input of a whole detached slider passes': rangePass('slider-detached'),
      'opacity: 1 on the range input of a whole detached slider fails with its value': opaqueRangeFail('slider-detached-opaque'),
      'opacity on a track moved to a detached shadow slider passes': rangePass('shadow-slider'),
      'opacity on a track moved to a nested shadow slider attached after the first parent notification passes': rangePass('shadow-nested'),
      'opacity on a track appended directly to a detached shadow root passes': rangePass('shadow-append'),
      'opacity on a track inserted before a child of a detached shadow root passes': rangePass('shadow-before'),
      'opacity on a track moved within detached light DOM and then into the shadow slider passes': rangePass('shadow-light-hop'),
      'opacity on the detached track before it moves into the shadow slider fails': rangeFail('shadow-write-before'),
      'opacity: 1 after the track returns from the shadow slider fails with its value': opaqueRangeFail('shadow-return-opaque'),
      'an unrelated stage inserted into a detached shadow root stays outside placement readings': (p) => !said(p).includes('button-detached-shadow-stage'),
      'a new stage in the shadow root of a formerly connected host stays outside placement readings': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-host-stage[data-part="button"]'))(p),
      'a detached child that gains a stage marker stays outside placement readings': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-host-marker[data-part="button"]'))(p),
      'moving a track to the shadow slider of a formerly connected host clears its former stage ownership': rangePass('shadow-formerly-connected'),
      'innerHTML in a shadow root attached after its host left does not register a stage': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-html-stage[data-part="button"]'))(p),
      'setHTMLUnsafe in an existing open shadow root after its host left does not register a stage': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-unsafe-stage[data-part="button"]'))(p),
      'opacity: 1 inside a real stage under a removed outer wrapper fails with its value': opaqueRangeFail('wrapper'),
      'a track removed from a never-connected stage marker has no former stage': rangePass('fake-stage'),
      'opacity on a track that stays detached across observer delivery fails': rangeFail('later-track'),
      'opacity on a track moved to an unrelated detached slider after observer delivery passes': rangePass('later-other-slider'),
      'opacity: 1 inside a detached real stage after observer delivery fails with its value': opaqueRangeFail('later-wrapper'),
      'opacity: 1 after a second wrapper removal fails with its value': opaqueRangeFail('double-removal'),
      'a transient write in a new detached shadow root fails by name': has(NOT_PLACEMENT('span#button-detached-shadow-write ""', 'color')),
      'a pre-styled child of a detached shadow root fails by name': has(NOT_PLACEMENT('span#button-detached-shadow-html ""', 'color')),
      'a synchronous write in a parsed nested shadow root fails by name': has(NOT_PLACEMENT('span#button-detached-nested-write ""', 'color')),
      'outerHTML in a detached declarative shadow root does not register a stage': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-replacement[data-part="button"]'))(p),
      'Range.insertNode into an unrelated detached slider clears former ownership': rangePass('range-insert'),
      'color on a wrapper in the same task as detachment fails by name': has(ON_ANCESTOR('div#button-detached-outer', 'color')),
      'color on a detached wrapper in a later task fails by name': has(ON_ANCESTOR('section#button-detached-inner', 'color')),
      'a detached wrapper that already has color when a real stage arrives fails by name': has(ON_ANCESTOR('div#button-detached-prepainted-wrapper', 'color')),
      'a detached wrapper with a never-connected stage marker passes': (p) => !said(p).includes('button-detached-fake-'),
      'horizontal top on a detached vertical thumb fails by name': has(SLOT_ORIENTATION('ui-slider-thumb#button-detached-thumb ""', 'top', '50%', 'ui-slider-thumb', [{ orientation: 'horizontal' }])),
      'horizontal width on a detached vertical indicator fails by name': has(SLOT_ORIENTATION('ui-slider-indicator#button-detached-indicator ""', 'width', '50%', 'ui-slider-indicator', [{ orientation: 'horizontal' }])),
      'opacity on an extracted track fails in the same task': rangeFail('extract-now'),
      'opacity on an extracted track fails after observer delivery': rangeFail('extract-later'),
      'opacity on an extracted track fails after removal from the fragment': rangeFail('extract-removed'),
    }),
  },
  {
    name: 'placement: a UI SDK dialog opened by a click and closed by Escape writes its scroll lock on the root element while it is open, and that passes',
    only: ['pressed'],
    layers: true,
    green: true,
    plant: all(
      (d) => row(d, DIALOG),
      (d) => json(d, (j) => ({ ...j, imports: [...j.imports, 'dialog'], layers: [DIALOG_LAYER] })),
      (d) => appendFileSync(join(d, 'press.mjs'), DIALOG_STEPS),
    ),
    expect: each({
      'every press step passed, the dialog opened and closed among them': (p) => lights(p).pressed?.pass === true && (p?.parts?.button?.steps ?? []).length > 0,
      'no fail names a style attribute: not the root element, not the dialog': (p) => !STYLE_FAIL.test(said(p)),
    }),
  },
  {
    name: 'placement: on an element that holds a stage, a property off the scroll lock on the root element, the scroll lock on body with no dialog open, and any property on a wrapper fail by name',
    only: ['pressed'],
    plant: all(
      (d) => row(d, '<div id="button-shadow-container"></div>'),
      (d) => inDemo(d, `${ABOVE}\n${transientWrite}\n{\n${SHADOW_ADOPTION_WRITES}\n}\n${OFFSCREEN_STAGE_WRITES}\n${SHADOW_CALLBACK_STYLES}`),
    ),
    expect: each({
      'color on the root element fails by name': has(NOT_LOCK('html', 'color')),
      'the scroll lock on body with no dialog open fails by name': has(NO_DIALOG('body', 'overflow-y')),
      'margin-top on the wrapper between body and the stage fails by name': has(ON_ANCESTOR('section#part-button', 'margin-top')),
      'color on a stage before its marker changes names the original stage': has(NOT_PLACEMENT('div#button-stage-renamed ""', 'color')),
      'color on a stage before its marker is removed names the original stage': has(NOT_PLACEMENT('div#button-stage-unmarked ""', 'color')),
      'color on a wrapper before its stage moves and changes name fails by name': has(ON_ANCESTOR('div#button-wrapper-moved', 'color')),
      'color on an empty wrapper fails once a stage moves in, even if it leaves before color is cleared': has(ON_ANCESTOR('div#button-prestyled-wrap', 'color')),
      'color on a wrapper fails when its child gains and loses a stage marker before color is cleared': has(ON_ANCESTOR('div#button-marked-wrap', 'color')),
      'a write in a shadow root parsed in a connected element fails by name': colorFail('connected-html'),
      'a write in a shadow root parsed in a connected shadow root fails by name': colorFail('connected-shadow-html'),
      'a write in a parsed host appended to a connected stage fails by name': colorFail('parsed-connected'),
      'a write in a parsed host appended to a detached stage fails by name': colorFail('parsed-detached'),
      'a color set through the style getter inside connectedCallback fails by name': colorFail('style-property'),
      'a color set through the style setter inside connectedCallback fails by name': colorFail('style-setter'),
      'a color set through setAttribute inside connectedCallback fails by name': colorFail('style-attribute'),
      'a color set and cleared through Attr.value inside connectedCallback fails by name': colorFail('attr-value'),
      'a CSSOM color cleared through Attr.value inside connectedCallback fails by name': colorFail('cssom-attr-value'),
      'a parsed option style removed through select.options inside connectedCallback fails by name': colorFail('check-shadow-option', 'option'),
      'setHTMLUnsafe preserves native parsing, errors, and custom element registration': setHTMLUnsafeParity,
      'same-origin subframes report only page shadow roots': subframeShadowReading,
      'custom element registration and construction work natively, even with a frozen prototype': (p) =>
        p?.errors?.every((error) => !error.includes('Uncaught ')) === true,
      'an element with a frozen prototype removes a styled option by index and its style fails by name': colorFail('check-shadow-frozen-option', 'option'),
      'a frozen element clears a parsed style through a namespaced Attr and the style fails by name': colorFail('frozen-attr-value'),
      'a frozen element clears a parsed style through CSSOM and the style fails by name': colorFail('frozen-cssom-clear'),
      'a frozen element clears a parsed style through the attributes map and the style fails by name': colorFail('frozen-attributes'),
      'a frozen element removes a styled option through options.remove and the style fails by name': colorFail('frozen-options-remove', 'option'),
      'a frozen element removes a styled option through select.length and the style fails by name': colorFail('frozen-select-length', 'option'),
      'a frozen element queries a select and removes a styled option through its index': colorFail('frozen-select-index-query', 'option'),
      'a frozen element traverses to a select and removes a styled option through its index': colorFail('frozen-select-index-traversal', 'option'),
      'a frozen element inside a form in a shadow root removes a styled option through the form controls collection': colorFail('frozen-form-in-root', 'option'),
      'a frozen element parsed through a connected host removes a styled option through the form controls collection': colorFail('frozen-form-direct', 'option'),
      'a frozen element parsed through a connected shadow root removes a styled option through the form controls collection': colorFail('frozen-form-shadow-receiver', 'option'),
      'a frozen select constructor removes its styled option without a DOM read': colorFail('frozen-select-constructor', 'option'),
      'a frozen element detaches the parsed host and its shadow style fails by name': colorFail('frozen-detach-host'),
      'a parsed option style removed by index inside connectedCallback fails by name': colorFail('check-shadow-indexed-option', 'option'),
      'a parsed style on a child removed inside connectedCallback fails by name': colorFail('remove-prestyled'),
      'a parsed style in a root emptied inside connectedCallback fails by name': colorFail('clear-prestyled'),
      'a color set through the style map inside a constructor fails by name': colorFail('constructor-map', 'check-shadow-constructor'),
      'a parsed option style removed by index after a constructor reads its shadow root fails by name': colorFail('constructor-option', 'option'),
      'an indexed option removal after a constructor reads ElementInternals.shadowRoot fails by name': colorFail('internals-indexed', 'option'),
      'options.remove after a constructor reads ElementInternals.shadowRoot fails by name': colorFail('internals-removed', 'option'),
      'a later write on a loose adopted stage fails by name': colorFail('adopted-loose', 'div'),
      'a later write on an adopted stage in the offscreen body fails by name': colorFail('adopted-in-body', 'div'),
    }),
  },
  {
    name: 'placement: the scroll lock stays while one of two dialog boxes is still open, and fails by name when left after the last one closes or given a value it never writes',
    only: ['pressed'],
    plant: all((d) => row(d, TWO), (d) => inDemo(d, ORDER)),
    expect: each({
      'the lock on the root element, kept and grown while one of two boxes is open, passes': (p) => /body was given/.test(said(p)) && !/html was given/.test(said(p)),
      'the lock left on body after the last box closed fails by name': has(NO_DIALOG('body', 'overflow-x')),
      'scroll-behavior: smooth fails by name, with its value': has(LOCK_VALUE('body', 'scroll-behavior', 'smooth', lock('scroll-behavior'))),
      '--scrollbar-width in em fails by name, with its value': has(LOCK_VALUE('body', '--scrollbar-width', '1em', lock('--scrollbar-width'))),
    }),
  },
  {
    name: 'placement: an element that holds a stage and hosts a shadow root fails by name, whatever its mode, however it was made, and whether it was made before or after the stage moved in',
    only: ['pressed'],
    plant: all((d) => inDemo(d, ABOVE_ROOTS)),
    expect: each({
      'an open root attached first, the stage moved in after': has(SHADOW_ABOVE('div#button-sh1')),
      'a closed root attached after the stage was inside its host': has(SHADOW_ABOVE('div#button-sh2')),
      'a closed root declared in markup, made by no attachShadow': has(SHADOW_ABOVE('div#button-sh3')),
      'an open root on the section that already holds the stage': has(SHADOW_ABOVE('section#part-button')),
    }),
  },
  {
    name: 'placement: a stage moved into a shadow root, with nothing styled around it, fails by name',
    only: ['pressed'],
    plant: all((d) => inDemo(d, INTO_ROOT)),
    expect: each({ 'the stage is outside the document itself': has(OUT_OF_DOCUMENT(STAGE)) }),
  },
  {
    name: 'placement: a stage moved into a new plain wrapper, with no shadow root anywhere, passes',
    only: ['pressed'],
    green: true,
    plant: all(
      (d) => row(d, ['extract-moved-fragment', 'extract-moved-track'].map(rangeFixture).join('\n')),
      (d) => inDemo(d, `${PLAIN}\n{\n${S}\n${transientWrite}\n${EXTRACTED_TRACK_MOVES}\n}`),
    ),
    expect: each({
      'every press step passed': (p) => lights(p).pressed?.pass === true,
      'no fail names a shadow root, the document or an unread holder': (p) => !ROOT_FAIL.test(said(p)),
      'appending the fragment to an unrelated detached slider clears former ownership': rangePass('extract-moved-fragment'),
      'appending the track to an unrelated detached shadow root clears former ownership': rangePass('extract-moved-track'),
    }),
  },
  {
    name: 'placement: on the stage with no script any style attribute fails by name, a listed property on a box and an empty one alike',
    direct: noScriptStage,
  },
]
