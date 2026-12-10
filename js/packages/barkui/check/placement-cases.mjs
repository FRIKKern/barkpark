// The selftest's cases for placement in a style attribute (check/placement.mjs): UI SDK's own placement passes; any
// other property, a box property off a box, an anchor name no box hangs from, and a property held only while a box
// was open fail by name; on an element that holds a stage only UI SDK's scroll lock passes, on the root element or
// body while a dialog is open; and on a stage with no script any style attribute fails.
import { appendFileSync, cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { noscript } from './proofs.mjs'
import { LOCK_VALUE, NO_DIALOG, NO_SCRIPT, NOT_A_BOX, NOT_ANCHORED, NOT_LOCK, NOT_PLACEMENT, NOT_VALUE, ON_ANCESTOR, OUT_OF_DOCUMENT, SCROLL_LOCK, SHADOW_ABOVE, SLOT_ORIENTATION, SLOT_VALUE, SLOTS, TRANSITION } from './placement.mjs'
import { all, edit, each, inDemo, lights } from './plants.mjs'
import { launch } from './acts.mjs'
import { installCensus, REFUSED, UNNAMED_CAN } from './layers.mjs'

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
// one cloned from a clonable root, so its host had no attachShadow call of its own; a closed one attached after the
// stage is already inside its host; an open one on the section that already holds the stage. Each slots the stage on.
const SLOT = "'<div><slot></slot></div>'"
const ABOVE_ROOTS = [
  S,
  "const sec = root.parentElement, one = document.createElement('div'), two = document.createElement('div')",
  "const made = document.createElement('div'); made.attachShadow({ mode: 'closed', clonable: true }).innerHTML = '<b><slot></slot></b>'",
  "const three = made.cloneNode(); three.id = 'button-sh3'",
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
// The census on a page of its own. A dialog added to an open root while its host is connected is seen, and one added
// once the host has left is not. setHTMLUnsafe and parseHTMLUnsafe parse markup with no declared root as usual. Given
// markup that declares a root, each is refused by name once and parses nothing: as a string, as TrustedHTML, and,
// under a default Trusted Types policy, as plain markup that policy could rewrite.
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
      const [sameTask, nextTask, connected, replayed] = Array.from({ length: 4 }, () => {
        const host = document.createElement('div')
        host.attachShadow({ mode: 'open' })
        return host
      })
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
      const plain = document.createElement('div')
      stage.append(plain)
      plain.setHTMLUnsafe('<dialog id="plain-unsafe"></dialog>')
      stage.append(Document.parseHTMLUnsafe('<dialog id="plain-document"></dialog>').body.firstChild)
      // The safe calls too, with a sanitizer that keeps everything it may keep.
      const keep = { sanitizer: { removeElements: [] } }
      const safe = document.createElement('div')
      stage.append(safe)
      safe.setHTML('<dialog id="plain-safe"></dialog>', keep)
      stage.append(Document.parseHTML('<dialog id="plain-safe-document"></dialog>', keep).body.firstChild)
      await new Promise((resolve) => setTimeout(resolve, 0))
      addDialog(nextTask.shadowRoot, 'detached-next-task')
    })
    const seen = await census({ name: 'button', json: {} })
    const parsed = await page.evaluate(() => {
      const stage = document.querySelector('main')
      const declared = (id) => '<div><template shadowrootmode="open"><dialog id="' + id + '"></dialog></template></div>'
      const before = stage.innerHTML
      stage.setHTMLUnsafe(declared('declared-element'))
      const host = document.createElement('div')
      stage.append(host)
      host.attachShadow({ mode: 'open' }).setHTMLUnsafe(declared('declared-shadow'))
      const parsed = Document.parseHTMLUnsafe(declared('declared-document'))
      // The safe calls keep a declared root when their sanitizer lets the template through.
      const keep = { sanitizer: { removeElements: [] } }
      stage.setHTML(declared('declared-safe-element'), keep)
      host.shadowRoot.setHTML(declared('declared-safe-shadow'), keep)
      const safeParsed = Document.parseHTML(declared('declared-safe-document'), keep)
      const policy = trustedTypes.createPolicy('check', { createHTML: (html) => html })
      stage.setHTMLUnsafe(policy.createHTML(declared('declared-trusted')))
      trustedTypes.createPolicy('default', { createHTML: (html) => html + declared('declared-by-policy') })
      stage.setHTMLUnsafe('<b>Plain</b>')
      const empty = (d) => !d.body.firstChild && !d.head.firstChild
      const wrong = { stage: stage.innerHTML !== before + '<div></div>', root: !!host.shadowRoot.firstChild, document: !empty(parsed), safeDocument: !empty(safeParsed) }
      return Object.keys(wrong).filter((k) => wrong[k]).join(', ')
    })
    const refused = await census({ name: 'button', json: {} })
    const want = {
      seen: ['while-connected', 'connected-before-delivery', 'plain-unsafe', 'plain-document', 'plain-safe', 'plain-safe-document'].map((id) => UNNAMED_CAN(`dialog#${id} ""`)),
      refused: [REFUSED.setHTMLUnsafe, REFUSED.parseHTMLUnsafe, REFUSED.setHTML, REFUSED.parseHTML],
    }
    const same = (a, b) => a.length === b.length && b.every((entry) => a.includes(entry))
    if (same(seen, want.seen) && same(refused, want.refused) && !parsed) return true
    console.log(`    expected ${JSON.stringify({ ...want, parsed: '' })}, found ${JSON.stringify({ seen, refused, parsed })}`)
    return false
  } finally {
    await browser.close()
  }
}
/** The census on a page of its own, `html` loaded with the census set; `run(arg)` then runs in the page. What the
    census says after, and what `run` gave back. */
async function censusPage(html, run, arg) {
  const browser = await launch()
  try {
    const context = await browser.newContext()
    const page = await context.newPage()
    const ref = await context.newPage()
    const census = await installCensus(page, [page, ref])
    await page.goto('data:text/html,' + encodeURIComponent(html))
    const ran = await page.evaluate(run, arg)
    return { said: await census({ name: 'button', json: {} }), ran }
  } finally {
    await browser.close()
  }
}
const sameSaid = (found, want) => {
  const same = found.said.length === want.length && want.every((entry) => found.said.includes(entry)) && found.ran === ''
  if (!same) console.log(`    expected ${JSON.stringify({ said: want, ran: '' })}, found ${JSON.stringify(found)}`)
  return same
}
// Under require-trusted-types-for 'script', a default policy rewrites plain markup inside the call, after the
// check reads it. A getter on the options object runs inside the call too, so it can make that policy after the
// check looked for one; and a refused parseHTMLUnsafe that parses an empty string instead hands that string to the
// policy as well. Each is refused by name, and nothing is parsed.
async function trustedTypesRefusals() {
  const csp = `<meta http-equiv="Content-Security-Policy" content="require-trusted-types-for 'script'">`
  const found = await censusPage(`<!doctype html>${csp}<main data-part="button"></main>`, () => {
    const stage = document.querySelector('main')
    const declared = (id) => '<div><template shadowrootmode="open"><dialog id="' + id + '"></dialog></template></div>'
    const wrong = []
    // The getter makes the default policy as the call reads its options.
    const options = {
      get sanitizer() {
        trustedTypes.createPolicy('default', { createHTML: (html) => (html === '' ? declared('from-empty') : html + declared('from-plain')) })
        return undefined
      },
    }
    stage.setHTMLUnsafe('<b>Plain</b>', options)
    if (stage.firstChild) wrong.push('setHTMLUnsafe with a getter on its options parsed ' + stage.innerHTML)
    if (!trustedTypes.defaultPolicy) trustedTypes.createPolicy('default', { createHTML: (html) => (html === '' ? declared('from-empty') : html) })
    const named = trustedTypes.createPolicy('check', { createHTML: (html) => html })
    const parsed = Document.parseHTMLUnsafe(named.createHTML(declared('declared-trusted')))
    if (parsed.body.firstChild || parsed.head.firstChild) wrong.push('a refused parseHTMLUnsafe gave back ' + parsed.documentElement.outerHTML)
    return wrong.join('; ')
  })
  return sameSaid(found, [REFUSED.setHTMLUnsafe, REFUSED.parseHTMLUnsafe])
}
// While the page is parsing, written markup is parsed like the rest, declared roots and all, so a write that
// declares one is refused by name, the name split across two writes too, and so is a write that leaves a tag open for
// the page's own markup after the script to finish, a quoted ">" in it too, or one a comment, RCDATA, RAWTEXT, script
// data or a CDATA section hides from a scan of tags; plain markup written then still parses.
const HIDDEN_SPLITS = {
  comment: '<!-- > <x title="--><template title=">" shadow',
  textarea: '<textarea><x title="</textarea><template title=">" shadow',
  title: '<title><x title="</title><template title=">" shadow',
  xmp: '<xmp><x title="</xmp><template title=">" shadow',
  script: '<script type="text/plain"><x title="</script><template title=">" shadow',
  style: '<style><x title="</style><template title=">" shadow',
  cdata: '<svg><![CDATA[ > <x title="]]></svg><template title=">" shadow',
}
// A string literal for a page's script that holds no "<", so no markup in it ends or escapes the script.
const literal = (text) => JSON.stringify(text).replace(/</g, '\\x3c')
async function writtenWhileLoading() {
  const declared = (id) => `<div id="${id}"><template shadowrootmode="open"><dialog></dialog></template></div>`
  const hidden = Object.entries(HIDDEN_SPLITS).map(([way, split]) => `<script>document.write(${literal(`<div id="written-hidden-${way}">${split}`)})</script>rootmode="open"><b>Hidden</b></template></div>`).join('')
  // The splits across a script and the page's own markup come first: a tag the split inside one script leaves open
  // would swallow what follows it.
  const found = await censusPage(`<!doctype html><main data-part="button">${hidden}<script>document.write('<div id="written-source"><template shadow')</script>rootmode="open"><b>Source</b></template></div><script>document.write('<div id="written-source-quoted"><template title=">" shadow')</script>rootmode="open"><b>Quoted</b></template></div><script>
document.write('<dialog id="written-plain"></dialog>')
document.write('<p id="written-quoted-plain" title="a>b"></p>')
document.write('${declared('written')}')
document.writeln('${declared('written-line')}')
document.write('<div id="written-split"><template shadow')
document.write('rootmode="open"><dialog></dialog></template></div>')
</script></main>`, (ways) => {
    const made = ['written', 'written-line', 'written-split', 'written-source', 'written-source-quoted', ...ways.map((way) => `written-hidden-${way}`)].filter((id) => document.getElementById(id)?.shadowRoot)
    if (!document.getElementById('written-quoted-plain')) made.push('no written-quoted-plain')
    return made.length ? 'a declared root was made: ' + made.join(', ') : ''
  }, Object.keys(HIDDEN_SPLITS))
  return sameSaid(found, [UNNAMED_CAN('dialog#written-plain ""'), REFUSED['document.write declared'], REFUSED['document.writeln declared']])
}
// A write into another document parses declared roots when that document's parser allows them: one parseHTMLUnsafe
// or parseHTML made, the empty one a refused call gives back too, and any document cloneNode copied, this page
// included, and one whose prototype was taken away. Each such write is refused by name and writes nothing, the name
// split across two writes into one document too; plain markup written into another document still parses.
async function writtenElsewhere() {
  const found = await censusPage('<!doctype html><main data-part="button"></main>', () => {
    const root = document.querySelector('main')
    const made = []
    const hosts = (d, way) => {
      for (const host of d.querySelectorAll('div')) if (host.shadowRoot) made.push(way)
    }
    // The review's repro: a styled option in a declared root, put into the stage by the caption setter and removed
    // by index.
    const d = Document.parseHTMLUnsafe('')
    d.write('<table><caption><div><template shadowrootmode="open"><select><option id="button-w" style="color: red">W</option></select></template></div></caption></table>')
    const caption = d.querySelector('caption')
    if (caption) {
      const table = root.appendChild(document.createElement('table'))
      table.caption = caption
      const select = caption.firstChild.shadowRoot?.firstChild
      if (select) {
        made.push('parseHTMLUnsafe')
        select[0] = null
      }
    }
    const declared = '<div><template shadowrootmode="open"><b>Declared</b></template></div>'
    const ways = {
      'a refused parseHTMLUnsafe': () => Document.parseHTMLUnsafe(declared),
      parseHTML: () => Document.parseHTML(''),
      'cloneNode of the page': () => document.cloneNode(),
      'cloneNode of a createHTMLDocument': () => document.implementation.createHTMLDocument().cloneNode(),
    }
    for (const [way, make] of Object.entries(ways)) {
      const doc = make()
      doc.writeln(declared)
      hosts(doc, way)
    }
    // A document with no prototype is still a document: Document.prototype.write, borrowed, writes into it.
    const bare = Document.parseHTMLUnsafe('')
    Object.setPrototypeOf(bare, null)
    Document.prototype.write.call(bare, declared)
    for (const host of Document.prototype.querySelectorAll.call(bare, 'div')) if (host.shadowRoot) made.push('a document with no prototype')
    const split = Document.parseHTMLUnsafe('')
    split.write('<div><template shadow')
    split.write('rootmode="open"><b>Split</b></template></div>')
    hosts(split, 'split')
    const plain = Document.parseHTMLUnsafe('')
    plain.write('<p id="plain">Plain</p>')
    if (!plain.getElementById('plain')) made.push('no plain markup')
    return made.length ? 'a declared root was made: ' + made.join(', ') : ''
  })
  return sameSaid(found, [REFUSED.parseHTMLUnsafe, REFUSED['document.write declared'], REFUSED['document.writeln declared']])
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

const unsafeHost = document.createElement('div')
unsafeHost.attachShadow({ mode: 'open' })
root.after(unsafeHost)
unsafeHost.remove()
unsafeHost.shadowRoot.setHTMLUnsafe('<div id="button-detached-unsafe-stage" data-part="button"></div>')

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

  const replacedHost = document.createElement('div')
  replacedHost.attachShadow({ mode: 'open' }).innerHTML = '<span>Replace me</span>'
  root.after(replacedHost)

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
        // A nested root copied from a clonable one into the detached root, put in by the table's caption setter, which
        // inserts it with no insertion method; its styled option is then removed by index, in the same task. Only the
        // copy is told, as cloneNode returns.
        const source = document.createElement('caption')
        source.appendChild(document.createElement('div')).attachShadow({ mode: 'open', clonable: true }).innerHTML = '<select><option id="button-detached-nested-write" ' + S + '="color: red">Nested</option></select>'
        const nested = source.cloneNode(true)
        shadow.appendChild(document.createElement('table')).caption = nested
        const nestedSelect = nested.firstChild.shadowRoot.firstChild
        nestedSelect[0] = null
        if (nestedSelect.length) throw new Error('the nested option is still in place')
        shadow.innerHTML = ''

        replacedHost.remove()
        replacedHost.shadowRoot.firstElementChild.outerHTML = '<div id="button-detached-replacement" data-part="button"></div>'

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

// A host whose open root was attached in another document, with a styled option parsed into it there, adopted into the
// stage by the table's caption setter, which inserts it with no insertion method, while the stage is connected and
// while it is detached; the option is then removed by index, in the same task. Only the calls that made the root and
// filled it in the other document tell it.
const SHADOW_ADOPTION_WRITES = `
const elsewhere = document.implementation.createHTMLDocument()
const adopt = (id) => {
  const caption = elsewhere.createElement('caption')
  const host = caption.appendChild(elsewhere.createElement('div'))
  host.attachShadow({ mode: 'open' }).innerHTML = '<select><option id="button-' + id + '" ' + S + '="color: red">Adopted</option></select>'
  root.appendChild(document.createElement('table')).caption = caption
  const select = host.shadowRoot.firstChild
  select[0] = null
  if (select.length || host.ownerDocument !== document) throw new Error('the option is still in place, or the host was not adopted')
}
adopt('adopted-root-connected')
const parent = root.parentElement, next = root.nextSibling
root.remove()
adopt('adopted-root-detached')
parent.insertBefore(root, next)
`

// A caption whose host's open root is clonable, copied by each call that clones, and put into the stage by the
// table's caption setter, which inserts it with no insertion method; its styled option is then removed by index,
// reached by plain traversal. Only the copy itself is ever told, as the call that made it returns.
const CLONE_WAYS = ['clone-node', 'import-node', 'clone-contents', 'clone-node-bare']
const CLONED_ROOT_WRITES = `
const copies = {
  'clone-node': (caption) => caption.cloneNode(true),
  // A node whose prototype was taken away is still a node: Node.prototype.cloneNode, borrowed, copies it.
  'clone-node-bare': (caption) => {
    Object.setPrototypeOf(caption, null)
    return Node.prototype.cloneNode.call(caption, true)
  },
  'import-node': (caption) => document.importNode(caption, true),
  'clone-contents': (caption) => {
    const range = document.createRange()
    range.selectNode(caption)
    return range.cloneContents().firstChild
  },
}
for (const way of ${JSON.stringify(CLONE_WAYS)}) {
  const caption = document.createElement('caption')
  document.createElement('div').append(caption)
  const source = caption.appendChild(document.createElement('div'))
  source.attachShadow({ mode: 'open', clonable: true }).innerHTML = '<select><option id="button-cloned-' + way + '" ' + S + '="color: red">Cloned</option></select>'
  const table = root.appendChild(document.createElement('table'))
  const copy = copies[way](caption)
  table.caption = copy
  const select = copy.firstChild.shadowRoot.firstChild
  select[0] = null
  if (select.length) throw new Error('the option is still in place')
}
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
  const stage = document.createElement('div')
  root.append(stage)
  // Each root is attached by attachShadow, and its markup, which declares no root, is parsed into it by setHTMLUnsafe.
  const intoRoot = (html) => {
    const host = document.createElement('div')
    stage.replaceChildren(host)
    host.attachShadow({ mode: 'open' }).setHTMLUnsafe(html)
  }
  // Parse each root separately so a callback cannot inherit a watch started by an earlier callback in the same parse.
  for (const id of Object.keys(actions)) {
    const paint = id.endsWith('prestyled') ? S + '="color: red"' : id.endsWith('attr-value') ? S + '=""' : ''
    intoRoot('<span id="button-' + id + '" ' + paint +
      '></span><check-shadow-style data-action="' + id + '"></check-shadow-style>')
  }
  for (const tag of ['check-shadow-option', 'check-shadow-frozen-option', 'check-shadow-indexed-option']) {
    intoRoot('<select><option id="button-' + tag + '" ' + S +
      '="color:red"></option></select><' + tag + '></' + tag + '>')
  }
  for (const id of Object.keys(frozenActions)) {
    const attrs = ' id="button-' + id + '" ' + S + '="color:red"'
    const target = id === 'frozen-options-remove' || id === 'frozen-select-length'
      ? '<select><option' + attrs + '></option></select>'
      : '<span' + attrs + '></span>'
    intoRoot(target + '<check-shadow-frozen-option data-action="' + id + '"></check-shadow-frozen-option>')
  }
  const indexedSelect = (id) => '<select><option id="button-' + id + '" ' + S + '="color:red"></option></select>'
  intoRoot('<check-shadow-frozen-option data-action="frozen-select-index-query">' +
    indexedSelect('frozen-select-index-query') + '</check-shadow-frozen-option>')
  intoRoot('<div>' + indexedSelect('frozen-select-index-traversal') +
    '</div><check-shadow-frozen-option data-action="frozen-select-index-traversal"></check-shadow-frozen-option>')
  intoRoot('<check-shadow-constructor id="button-constructor-map"></check-shadow-constructor>')

  const registered = customElements.get('check-shadow-frozen-option') === FrozenElement
  let constructed = false
  try {
    constructed = new FrozenElement() instanceof FrozenElement
  } catch {}
  if (!registered || !constructed) reportError(new Error('frozen element registration: get=' + registered + ', new=' + constructed))
}
`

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
      'a shadow root contributes dialogs added while its host is connected, and markup that declares a root is refused by name': disconnectedShadowDialogs,
      'under a Trusted Types policy, a getter on the options and a refused parseHTMLUnsafe make no root, and both are refused by name': trustedTypesRefusals,
      'markup written while the page is parsing that declares a root or leaves a tag open is refused by name, and plain markup written then parses': writtenWhileLoading,
      'markup written into a document parseHTMLUnsafe, parseHTML or cloneNode made that declares a root is refused by name, and plain markup written there parses': writtenElsewhere,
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
      'a styled option in a nested root cloned into a detached root, put in by the caption setter and removed by index, fails by name': has(NOT_PLACEMENT('option#button-detached-nested-write "Nested"', 'color')),
      'outerHTML in a detached shadow root does not register a stage': (p) => !has(OUT_OF_DOCUMENT('div#button-detached-replacement[data-part="button"]'))(p),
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
    plant: all((d) => inDemo(d, `${ABOVE}\n${transientWrite}\n{\n${SHADOW_ADOPTION_WRITES}\n}\n{\n${CLONED_ROOT_WRITES}\n}\n${OFFSCREEN_STAGE_WRITES}\n${SHADOW_CALLBACK_STYLES}`)),
    expect: each({
      'color on the root element fails by name': has(NOT_LOCK('html', 'color')),
      'the scroll lock on body with no dialog open fails by name': has(NO_DIALOG('body', 'overflow-y')),
      'margin-top on the wrapper between body and the stage fails by name': has(ON_ANCESTOR('section#part-button', 'margin-top')),
      'color on a stage before its marker changes names the original stage': has(NOT_PLACEMENT('div#button-stage-renamed ""', 'color')),
      'color on a stage before its marker is removed names the original stage': has(NOT_PLACEMENT('div#button-stage-unmarked ""', 'color')),
      'color on a wrapper before its stage moves and changes name fails by name': has(ON_ANCESTOR('div#button-wrapper-moved', 'color')),
      'color on an empty wrapper fails once a stage moves in, even if it leaves before color is cleared': has(ON_ANCESTOR('div#button-prestyled-wrap', 'color')),
      'color on a wrapper fails when its child gains and loses a stage marker before color is cleared': has(ON_ANCESTOR('div#button-marked-wrap', 'color')),
      'a color set through the style getter inside connectedCallback fails by name': colorFail('style-property'),
      'a color set through the style setter inside connectedCallback fails by name': colorFail('style-setter'),
      'a color set through setAttribute inside connectedCallback fails by name': colorFail('style-attribute'),
      'a color set and cleared through Attr.value inside connectedCallback fails by name': colorFail('attr-value'),
      'a CSSOM color cleared through Attr.value inside connectedCallback fails by name': colorFail('cssom-attr-value'),
      'an option style parsed into a root and removed through select.options inside connectedCallback fails by name': colorFail('check-shadow-option', 'option'),
      'custom element registration and construction work natively, even with a frozen prototype': (p) =>
        p?.errors?.every((error) => !error.includes('Uncaught ')) === true,
      'an element with a frozen prototype removes a styled option by index and its style fails by name': colorFail('check-shadow-frozen-option', 'option'),
      'a frozen element clears a style parsed into a root through a namespaced Attr and the style fails by name': colorFail('frozen-attr-value'),
      'a frozen element clears a style parsed into a root through CSSOM and the style fails by name': colorFail('frozen-cssom-clear'),
      'a frozen element clears a style parsed into a root through the attributes map and the style fails by name': colorFail('frozen-attributes'),
      'a frozen element removes a styled option through options.remove and the style fails by name': colorFail('frozen-options-remove', 'option'),
      'a frozen element removes a styled option through select.length and the style fails by name': colorFail('frozen-select-length', 'option'),
      'a frozen element queries a select and removes a styled option through its index': colorFail('frozen-select-index-query', 'option'),
      'a frozen element traverses to a select and removes a styled option through its index': colorFail('frozen-select-index-traversal', 'option'),
      'a frozen element detaches the root\'s host and its shadow style fails by name': colorFail('frozen-detach-host'),
      'an option style parsed into a root and removed by index inside connectedCallback fails by name': colorFail('check-shadow-indexed-option', 'option'),
      'a style parsed into a root on a child removed inside connectedCallback fails by name': colorFail('remove-prestyled'),
      'a style parsed into a root emptied inside connectedCallback fails by name': colorFail('clear-prestyled'),
      'a color set through the style map inside a constructor fails by name': colorFail('constructor-map', 'check-shadow-constructor'),
      ...Object.fromEntries(['connected', 'detached'].map((at) => [`a styled option in a root attached in another document, its host adopted into the ${at} stage by the caption setter and the option removed by index, fails by name`, has(NOT_PLACEMENT(`option#button-adopted-root-${at} "Adopted"`, 'color'))])),
      ...Object.fromEntries(CLONE_WAYS.map((way) => [`a styled option in a root copied by ${way}, put in by the caption setter and removed by index, fails by name`, has(NOT_PLACEMENT(`option#button-cloned-${way} "Cloned"`, 'color'))])),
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
      'a closed root cloned from a clonable one, made by no attachShadow of its own': has(SHADOW_ABOVE('div#button-sh3')),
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
