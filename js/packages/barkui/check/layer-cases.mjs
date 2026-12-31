// The selftest's cases for the top layer (check/layers.mjs): a box the part names is read open, on the ground the
// page really draws behind it; what can open in the top layer and no layer names is a fail by name, open or not;
// and a named box that opens late fails by name.
import { clickOn, launch, press } from './acts.mjs'
import { appendFileSync, cpSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom, skinNames, tokensPath } from '../build/showroom.mjs'
import { open, readStop, stopFails } from './proofs.mjs'
import { readView, skipped, UNSEEN_UNDER, verdict } from './reading.mjs'
import { all, both, DRAWN, each, edit, esc, inDemo, reasons, skinsSay } from './plants.mjs'
import { FRAME, installCensus, LATE, looks, NOT_OWN, REFUSED, UNNAMED_CAN } from './layers.mjs'
import { LISTS } from './motion.mjs'
import { installHelpers, source } from './probes.mjs'

// A details popover the "Details" button opens by a click, drawn in the top layer at the page's top left: outside
// the stage's own box, and over the page header, not over its DOM parent.
const POPOVER = `
<div data-demo-row>
  <span data-demo-label>Popover</span>
  <ui-button><button id="button-pop-open" data-slot="button" type="button" popovertarget="button-pop">Details</button></ui-button>
  <div id="button-pop" popover>Saved two minutes ago</div>
</div>
`
// More boxes for the two top-layer runs: one the demo opens at the start and keeps open (no layer names it), a
// tooltip shown only while its button has focus (no layer names it), and a hint shown only while the pointer is on
// its button (opened by hover, closed by the pointer leaving).
const MORE = `
<div data-demo-row>
  <span data-demo-label>More boxes</span>
  <div id="button-open" popover="manual">Always open</div>
  <ui-button><button id="button-tip-open" data-slot="button" type="button">Info</button></ui-button>
  <div id="button-tip" popover="manual">Shown on focus</div>
  <ui-button><button id="button-hint-open" data-slot="button" type="button">Hint</button></ui-button>
  <div id="button-hint" popover="manual">Shown on hover</div>
</div>
<div data-demo-row>
  <span data-demo-label>Never read open</span>
  <ui-button><button id="button-late-open" data-slot="button" type="button">Later</button></ui-button>
  <div id="button-late" popover="manual">Shown late</div>
  <span id="button-span">On a span</span>
  <div id="button-span-tip" popover="manual">Shown on the span</div>
  <dialog id="button-dlg">Never opened</dialog>
  <div id="button-plain">Given popover</div>
  <ui-button><button id="button-slow-open" data-slot="button" type="button">Slow</button></ui-button>
  <div id="button-slow" popover="manual">Shown slowly</div>
</div>
`
// The hint the hint run reads open: shown while the pointer is on its button.
const HINT_JS = "{ const b = root.querySelector('#button-hint-open'), t = root.querySelector('#button-hint'); b.addEventListener('mouseenter', () => t.showPopover()); b.addEventListener('mouseleave', () => t.hidePopover()) }"
// What the unnamed and census runs both plant: the boxes that open, at once or late.
const BOXES_JS = [
  "root.querySelector('#button-open').showPopover()",
  "{ const b = root.querySelector('#button-tip-open'), t = root.querySelector('#button-tip'); b.addEventListener('focus', () => t.showPopover()); b.addEventListener('blur', () => t.hidePopover()) }",
  HINT_JS,
  // Shown 400 ms after focus or hover, as real tooltips are; leaving clears the timer.
  "{ const late = (b, t, shows, hides) => { let k = 0; for (const e of shows) b.addEventListener(e, () => { clearTimeout(k); k = setTimeout(() => t.matches(':popover-open') || t.showPopover(), 400) }); for (const e of hides) b.addEventListener(e, () => { clearTimeout(k); if (t.matches(':popover-open')) t.hidePopover() }) }; late(root.querySelector('#button-late-open'), root.querySelector('#button-late'), ['focus', 'mouseenter'], ['blur', 'mouseleave']); late(root.querySelector('#button-slow-open'), root.querySelector('#button-slow'), ['mouseenter'], ['mouseleave']) }",
].join('\n')
// What only the census run plants: boxes that never open while the check looks.
const CENSUS_JS = [
  // On hover over a plain span, which the check never drives.
  "{ const b = root.querySelector('#button-span'), t = root.querySelector('#button-span-tip'); b.addEventListener('mouseenter', () => t.showPopover()); b.addEventListener('mouseleave', () => t.hidePopover()) }",
  // On focus, a box that carries popover is made and gone again within the task, and a plain box carries popover
  // as long: neither is in the document as such at any look.
  "root.querySelector('#button-tip-open').addEventListener('focus', () => { const row = root.querySelector('#button-plain'), made = document.createElement('div'); made.id = 'button-made'; made.textContent = 'Made on focus'; made.popover = 'manual'; row.after(made); row.popover = 'manual'; setTimeout(() => { made.remove(); row.removeAttribute('popover') }, 0) })",
  // Shadow roots attached after their host is in the page, each gone again before the next look: on focus, an
  // empty host; a task later, a root on it holding a box shown at once and a second host; a task later, a root on
  // that one holding a dialog; and a root attached by another window's attachShadow (a frame's). A task after,
  // all of it is gone.
  "root.querySelector('#button-tip-open').addEventListener('focus', () => { const row = root.querySelector('#button-plain'), host = document.createElement('div'), far = document.createElement('div'), frame = document.createElement('iframe'); frame.id = 'button-frame'; row.after(host, far); document.body.append(frame); const attach = frame.contentWindow.Element.prototype.attachShadow; setTimeout(() => { const r = host.attachShadow({ mode: 'open' }), box = document.createElement('div'), inner = document.createElement('span'); box.id = 'button-in-root'; box.textContent = 'In a late root'; box.popover = 'manual'; r.append(box, inner); box.showPopover(); const f = attach.call(far, { mode: 'open' }); f.innerHTML = '<div id=\"button-by-frame\" popover=\"manual\">By a frame</div>'; setTimeout(() => { inner.attachShadow({ mode: 'open' }).innerHTML = '<dialog id=\"button-in-inner\">In a root in a late root</dialog>'; setTimeout(() => { host.remove(); far.remove(); frame.remove() }, 0) }, 0) }, 0) })",
  // A box parsed from markup that declares no shadow root, which setHTMLUnsafe parses as usual, on focus, gone a task
  // later.
  "root.querySelector('#button-tip-open').addEventListener('focus', () => { const row = root.querySelector('#button-plain'), box = document.createElement('div'); row.after(box); box.setHTMLUnsafe('<div id=\"button-parsed\" popover=\"manual\">Parsed from markup</div>'); setTimeout(() => box.remove(), 0) })",
  // Made by the demo as the page loads and gone a task later, before the check's first look.
  "{ const made = document.createElement('div'); made.id = 'button-at-load'; made.textContent = 'Made at load'; made.popover = 'manual'; root.querySelector('#button-plain').after(made); setTimeout(() => made.remove(), 0) }",
].join('\n')
const HINT = { box: '#button-hint', open: { hover: '#button-hint-open' }, close: { leave: true } }
const SLOW = { box: '#button-slow', open: { hover: '#button-slow-open' }, close: { leave: true } }
const since = { n: 0, ms: 0 }
export const withPopover = (d) => appendFileSync(join(d, 'example.html'), POPOVER)
const LAYER = { box: '#button-pop', open: { click: '#button-pop-open' }, close: { keys: ['Escape'] } }
export const named = (d, layers = [LAYER]) => edit(join(d, 'part.json'), (s) => JSON.stringify({ ...JSON.parse(s), layers }, null, 2))
/** Faint text in a white box drawn in the top layer at the page's left edge, `top` px down: outside the stage. */
const faint = (id, top) => `#${id} { position: absolute; inset: auto; left: 8px; top: ${top}px; margin: 0; padding: 8px 12px; border: 0; background-color: rgb(255, 255, 255); color: rgb(185, 185, 185); font: 16px/1.4 sans-serif; }`
const UNNAMED_AT = (box) => `${box} is open in the top layer during the reading, and no layer in part.json names it`
const can = (box) => skinsSay(new RegExp(esc(UNNAMED_CAN(box))))

// The census knows the check's own two pages by identity, and the list is closed both ways: a page the check's own
// code opens after the census is refused like any other, and a census set before the reference page is open, or on
// a context that holds a third page, is red by name. The rows that always make a page keep the case from passing
// by making none.
async function ownTwoPages() {
  const browser = await launch()
  const part = { name: 'x', json: {} }
  const two = async () => {
    const context = await browser.newContext()
    const page = await context.newPage()
    const ref = await context.newPage()
    return { context, page, ref }
  }
  const look = async (page, own) => {
    const census = await installCensus(page, own)
    await page.setContent('<!doctype html><p>A page</p>')
    return census
  }
  const red = async (run) => run().then(() => false, (e) => e.message === NOT_OWN)
  try {
    const rows = {}
    {
      const { context, page, ref } = await two()
      rows["the check's own two pages, opened before the census, are not refused"] = (await (await look(page, [page, ref]))(part)).length === 0
      await context.close()
    }
    {
      const { context, page, ref } = await two()
      const census = await look(page, [page, ref])
      const third = await context.newPage()
      if (!third.isClosed()) await third.waitForEvent('close', { timeout: 5000 }).catch(() => {})
      const said = await census(part)
      rows["a third page the check's own code opens after the census, refused by name and closed"] = third.isClosed() && said.length === 1 && said[0] === REFUSED.page
      await context.close()
    }
    {
      const context = await browser.newContext()
      const page = await context.newPage()
      rows['the reference page opened after the census: a census set on the part\'s page alone is red by name'] = await red(() => installCensus(page, [page]))
      rows['a list that names one page twice, red by name'] = await red(() => installCensus(page, [page, page]))
      await context.close()
    }
    {
      const { context, page, ref } = await two()
      await context.newPage()
      rows['a census set on a context that holds a third page, red by name'] = await red(() => installCensus(page, [page, ref]))
      await context.close()
    }
    // Ways that may make a page or not, by the machine (the modifier for a background tab is not the same on every
    // system): each says whether it made one, and a page it made is refused by name and closed, once.
    // The checker's input (check/acts.mjs) reads its rest step through the page's helpers: here in the page's own world.
    const helped = async (page) => {
      page.barkCheck = (fn, arg = null) => page.evaluate(`(async () => { await globalThis.__barkCheck?.toRest?.(); return (${source(fn)})(${JSON.stringify(arg)}) })()`)
      await page.barkCheck(installHelpers, LISTS)
    }
    const MAY = {
      'Control click on a link': async (page) => {
        await helped(page)
        await clickOn(page, '#a', { modifiers: ['Control'] })
      },
      'Control+Enter on a link': async (page) => {
        await helped(page)
        await page.evaluate(() => document.getElementById('a').focus({ preventScroll: true }))
        await press(page, 'Control+Enter')
      },
      'a script Control click on a link': (page) => page.evaluate(() => document.getElementById('a').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true }))),
    }
    // Side by side, each in a context of its own: the case waits once, not once per way.
    const tried = await Promise.all(
      Object.entries(MAY).map(async ([way, act]) => {
        const { context, page, ref } = await two()
        const census = await installCensus(page, [page, ref])
        await page.setContent('<!doctype html><a id="a" href="about:blank#a">A link</a>')
        const made = []
        context.on('page', (p) => made.push(p))
        await act(page)
        await page.waitForTimeout(700)
        await Promise.all(made.map((p) => p.isClosed() || p.waitForEvent('close', { timeout: 5000 }).catch(() => {})))
        const said = await census(part)
        const ok = made.length ? made.length === 1 && made[0].isClosed() && said.length === 1 && said[0] === REFUSED.page : said.length === 0
        await context.close()
        return [way, made.length > 0, ok]
      }),
    )
    for (const [way, made, ok] of tried) {
      console.log(`    ${way}: made a page: ${made ? 'yes' : 'no'}`)
      rows[`${way}: a page it makes is refused by name and closed, once`] = ok
    }
    return each(Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, () => v])))()
  } finally {
    await browser.close()
  }
}

/** The same box over two grounds of the page: white and black. Its text is mid grey, under 4.5:1 on white and over
    it on black; the box itself has no fill, so the only ground is what the page draws behind it. On white it fails
    by its contrast alone; on black it passes, drawn as itself against its words drawn alone on that same ground. */
async function overTwoGrounds() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    withPopover(join(dir, 'button'))
    named(join(dir, 'button'))
    appendFileSync(join(dir, 'button', 'example.html'), '<div data-demo-row><div id="button-white"></div><div id="button-black"></div></div>\n')
    const css = [
      '#button-white, #button-black { display: block; width: 320px; height: 96px; }',
      '#button-white { background-color: rgb(255, 255, 255); }',
      '#button-black { background-color: rgb(0, 0, 0); }',
      '#button-pop { position: absolute; inset: auto; margin: 0; padding: 8px 12px; border: 0; background-color: transparent; color: rgb(140, 140, 140); font: 16px/1.4 sans-serif; }',
    ].join('\n')
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, plantCss: css })
    const part = built.parts.find((x) => x.name === 'button')
    const page = await open({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] }, { scale: 2, height: 1600 })
    await clickOn(page, '#button-pop-open')
    const readings = {}
    for (const ground of ['white', 'black']) {
      // The check moves the box over the middle of that ground: the box's DOM parent stays the same row.
      await page.barkCheck((id) => {
        const g = document.getElementById(id).getBoundingClientRect()
        const pop = document.getElementById('button-pop')
        pop.style.setProperty('left', `${Math.round(g.left + scrollX + 24)}px`)
        pop.style.setProperty('top', `${Math.round(g.top + scrollY + 24)}px`)
      }, `button-${ground}`)
      await page.barkCheck((_, mark) => window.__barkCheck.settle(mark))
      const v = await readView(page, part)
      const t = v.things.find((x) => x.kind === 'text' && x.at.startsWith('div#button-pop '))
      readings[ground] = { ratio: t?.ratio, draws: t?.draws, match: t?.match, share: t?.share, fails: verdict(v).fails.filter((f) => f.includes('div#button-pop ')) }
    }
    const { white, black } = readings
    const held =
      white.draws && black.draws && white.ratio < 4.5 && black.ratio > 4.5 && black.ratio - white.ratio > 1.5 &&
      white.fails.length === 1 && /^drawn text [\d.]+:1 at div#button-pop /.test(white.fails[0]) && black.fails.length === 0
    if (!held) console.log(`    over white: ${JSON.stringify(white)}; over black: ${JSON.stringify(black)}`)
    return held
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

/** The words every UNSEEN_UNDER fail starts with, whatever element it names. */
const UNSEEN_ANY = UNSEEN_UNDER('\u0000').split('\u0000')[0]

/** A capture skipped where the reading reads it is red by name, never green. The popover with no fill of its own,
    over the page: read as the check reads it, it takes the capture behind it and passes the reading's own rows; told
    that nothing in it stands on the page behind (seeThrough) it reads its ground all the same, and that is red by
    name. Told that the button stage holds no graphic or the checkbox stage holds no mark, the reading stops
    and names the icon or tick. */
async function wrongSkips() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    cpSync(join(partsDir, 'checkbox'), join(dir, 'checkbox'), { recursive: true })
    withPopover(join(dir, 'button'))
    named(join(dir, 'button'))
    const css = '#button-pop { position: absolute; inset: auto; left: 8px; top: 8px; margin: 0; padding: 8px 12px; border: 0; background-color: transparent; color: rgb(0, 0, 0); font: 16px/1.4 sans-serif; }'
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, plantCss: css })
    const url = pathToFileURL(built.file).href
    const part = built.parts.find((x) => x.name === 'button')
    const page = await open({ browser, url, part: part.name, errors: [] }, { scale: 2, height: 1600 })
    await clickOn(page, '#button-pop-open')
    const at = 'div#button-pop "Saved two minutes ago"'
    const rows = {}
    const before = { ...skipped }
    const sound = verdict(await readView(page, part)).fails
    rows['a box with no fill, read as the check reads it: the capture behind it taken, and no ground read unseen'] = skipped.under === before.under && !sound.some((f) => f.includes(UNSEEN_ANY))
    await page.barkCheck(() => {
      window.__barkCheck.seeThrough = () => false
    })
    const told = verdict(await readView(page, part)).fails
    rows['the same box, the capture behind it skipped by a wrong answer: its ground read unseen, red by name'] = told.includes(UNSEEN_UNDER(at))
    await page.barkCheck(() => {
      const things = window.__barkCheck.things
      window.__barkCheck.things = (root) => ({ ...things(root), graphics: 0 })
    })
    const icons = await readView(page, part).then(() => 'read', (e) => String(e.message))
    rows['the stage with its icons, the capture with every graphic unpainted skipped by a wrong count: red by name'] = icons.includes('the check took no capture with every graphic unpainted, as the reading held no graphic, yet it reads the graphic at ')
    const checkbox = built.parts.find((x) => x.name === 'checkbox')
    const checkboxPage = await open({ browser, url, part: checkbox.name, errors: [] }, { scale: 2, height: 1600 })
    await checkboxPage.barkCheck(() => {
      const things = window.__barkCheck.things
      window.__barkCheck.things = (root) => ({ ...things(root), marks: false })
    })
    const mark = await readView(checkboxPage, checkbox).then(() => 'read', (e) => String(e.message))
    rows['the checked checkbox, the capture with its tick unpainted skipped by a wrong answer: red by name'] = mark.includes('the check took no capture without the mark it reads at ui-checkbox#checkbox-terms "Accept the terms"')
    if (!Object.values(rows).every(Boolean)) console.log(`    with the capture: ${JSON.stringify(sound)}; told none stands on it: ${JSON.stringify(told)}; told no graphic: ${icons}; told no mark: ${mark}`)
    return each(Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, () => v])))()
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

// A named box with no fill of its own, holding one highlighted row and one plain button, each on a fill of its own:
// the ground of each is what the page draws behind the box, read from the capture behind it.
const ROW_POPOVER = `
<div data-demo-row>
  <span data-demo-label>A row in a popover</span>
  <ui-button><button id="button-rows-open" data-slot="button" type="button" popovertarget="button-rows">Rows</button></ui-button>
  <div id="button-rows" popover><div id="button-row" role="menuitem" tabindex="-1" data-highlighted="">Rename</div><button id="button-in-rows" type="button">Plain</button></div>
</div>
`
const ROW_LAYER = { box: '#button-rows', open: { click: '#button-rows-open' }, close: { keys: ['Escape'] } }
const UNREAD_ROW = (at) => `the ground under the highlighted row at ${at} could not be read`
const UNREAD_CONTROL = (at) => `the ground under the control at ${at} could not be read`

/** A highlighted row or a control whose ground cannot be read is red by name, never green. Read as the check reads
    it, the ground of each comes from the capture behind its box, and no such fail is said. Then that capture is
    taken as before, but reads no colour where the box stands, as a sample outside the capture does: the row and
    the button are each red by name, where a comparison with no colour would hold no fail. */
async function unreadGround() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    appendFileSync(join(dir, 'button', 'example.html'), ROW_POPOVER)
    named(join(dir, 'button'), [ROW_LAYER])
    const css = [
      '#button-rows { position: absolute; inset: auto; left: 8px; top: 8px; margin: 0; padding: 8px; border: 0; background-color: transparent; color: rgb(0, 0, 0); font: 16px/1.4 sans-serif; }',
      '#button-row { display: block; padding: 4px 8px; background-color: rgb(225, 225, 225); }',
      '#button-in-rows { display: block; margin-top: 4px; padding: 4px 8px; border: 1px solid rgb(0, 0, 0); background-color: rgb(255, 255, 255); color: rgb(0, 0, 0); font: inherit; }',
    ].join('\n')
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, plantCss: css })
    const part = built.parts.find((x) => x.name === 'button')
    const page = await open({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] }, { scale: 2, height: 1600 })
    await clickOn(page, '#button-rows-open')
    const at = 'div#button-row "Rename"'
    const plain = 'button#button-in-rows "Plain"'
    const rows = {}
    const before = { ...skipped }
    const sound = verdict(await readView(page, part)).fails
    rows['a highlighted row and a button in a box with no fill, read as the check reads it: the capture behind the box taken, and their ground read'] = skipped.under === before.under && !sound.some((f) => f.includes(UNREAD_ROW(at)) || f.includes(UNREAD_CONTROL(plain)))
    await page.barkCheck(() => {
      const h = window.__barkCheck
      const under = h.under
      h.under = async (...args) => {
        await under(...args)
        const read = h.state.under
        if (read) h.state.under = (el) => (el.id === 'button-rows' ? null : read(el))
      }
    })
    const told = verdict(await readView(page, part)).fails
    rows['the same row, its ground reading no colour from the capture: red by name'] = told.some((f) => f.startsWith(UNREAD_ROW(at)))
    rows['the same button, its ground reading no colour from the capture: red by name, its 3:1 boundary not passed in silence'] = told.some((f) => f.startsWith(UNREAD_CONTROL(plain)))
    if (!Object.values(rows).every(Boolean)) console.log(`    read as the check reads it: ${JSON.stringify(sound)}; its ground no colour: ${JSON.stringify(told)}`)
    return each(Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, () => v])))()
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

// A named box with no fill of its own, opened by its button, holding one button that draws the sheet's focus ring: a
// Tab from the opener lands on it, inside the open box, where the focus walk reads its ring.
const TAB_POPOVER = `
<div data-demo-row>
  <span data-demo-label>A Tab stop in a popover</span>
  <ui-button><button id="button-stops-open" data-slot="button" type="button" popovertarget="button-stops">Stops</button></ui-button>
  <div id="button-stops" popover><ui-button><button id="button-in-stops" data-slot="button" type="button">Inside</button></ui-button></div>
</div>
`
const STOPS_LAYER = { box: '#button-stops', open: { click: '#button-stops-open' }, close: { keys: ['Escape'] } }
const UNREAD_STOP = (at) => `focus on ${at}: the ground under it could not be read`

/** A Tab stop whose ground cannot be read is red on the focus light by name, never left unmeasured. The focus walk
    reads each stop as readStop does and fails it as stopFails says, with no capture behind the open boxes kept: a
    button in an open box with no fill, reached by Tab, has no ground to read its ring against there. Given a ground
    that reads (white, as a capture would give it), the same stop's ring is measured and passes; with none, it is red
    by name, where a comparison with no colour held no fail and the stop was neither measured nor failed. */
async function unreadStop() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    appendFileSync(join(dir, 'button', 'example.html'), TAB_POPOVER)
    named(join(dir, 'button'), [STOPS_LAYER])
    const css = '#button-stops { position: absolute; inset: auto; left: 8px; top: 8px; margin: 0; padding: 8px; border: 0; background-color: transparent; }'
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, plantCss: css })
    const part = built.parts.find((x) => x.name === 'button')
    const page = await open({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] }, { scale: 2, height: 1600 })
    await clickOn(page, '#button-stops-open')
    await press(page, 'Tab')
    const at = 'button#button-in-stops "Inside"'
    const rows = {}
    await page.barkCheck(() => {
      window.__barkCheck.state.under = () => [255, 255, 255, 1]
    })
    const sound = await readStop(page, part.name)
    rows['Tab from the opener lands on the button in the open box with no fill'] = sound.at === at
    rows['that stop on a ground that reads (white, as a capture there gives it): its ring measured, and no fail'] = Number.isFinite(sound.ratio) && !stopFails(sound).length
    // As on the focus walk: no capture behind the open boxes is kept (layers.mjs under).
    await page.barkCheck(() => window.__barkCheck.under(null))
    const told = await readStop(page, part.name)
    rows['that stop, its ground no colour as on the focus walk: red on the focus light by name, never left unmeasured'] = stopFails(told).some((f) => f.startsWith(UNREAD_STOP(at)))
    if (!Object.values(rows).every(Boolean)) console.log(`    on white: ${JSON.stringify(sound)}; its ground no colour: ${JSON.stringify(told)}, fails ${JSON.stringify(stopFails(told))}`)
    return each(Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, () => v])))()
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}

// Four runs hold the top-layer readings and the census (each plant asserts its own fail), each under the selftest's
// time for one case: the first reads the named popover open, the second unnamed boxes open and a named box late,
// the third the named hint open, the fourth the boxes the census must name.
// Every view the skins light reads: each skin of the sheet in light and dark.
const VIEWS = 2 * skinNames(readFileSync(tokensPath, 'utf8')).length
const BOXES_CSS = [faint('button-pop', 8), faint('button-open', 72), faint('button-tip', 136), faint('button-hint', 200)].join('\n')
/** What one open state and the looks after real input cost on this runner, for the record (the hosted job prints it). */
const measured = (p) => {
  const m = p?.parts?.button?.measures?.layers
  if (m) console.log(`    the top layer: ${m.readings} readings open in ${m.seconds} s, ${(m.seconds / m.readings).toFixed(2)} s each`)
  return m
}
/** The first run's rows: the named popover read open. `m` is the part's measure of its layers. */
const popoverRows = (m) => ({
  'a named popover, opened by a click, read open': both(/with #button-pop open: drawn text [\d.]+:1 at div#button-pop "Saved two minutes ago"/),
  'every layer that opens at once read in every view': () => m?.readings === VIEWS,
})
/** The second run's rows: boxes no layer names read open, and a named box that opens late. */
const unnamedRows = () => ({
  // In the reading's own form ("<skin> <scheme> on base: …"), so only the reading holds it, not the looks.
  'a box open from the start, named by no layer, in the reading': both(new RegExp(`^\\w+ (light|dark) on base: ${esc(UNNAMED_AT('div#button-open "Always open"'))}$`)),
  'a tooltip open only at its Tab stop, named by no layer': both(new RegExp(`^\\w+ (light|dark): Tab to button#button-tip-open "Info": ${esc(UNNAMED_AT('div#button-tip "Shown on focus"'))}$`)),
  'a named box that opens 400 ms after its input': both(new RegExp(esc(LATE('the layer #button-slow')))),
})
/** The third run's rows: the named hint read open. `m` is the part's measure of its layers. */
const hintRows = (m) => ({
  'a named hint, opened by hover, read open': both(/with #button-hint open: drawn text [\d.]+:1 at div#button-hint "Shown on hover"/),
  'the named hint read in every view': () => m?.readings === VIEWS,
})
/** The fourth run's rows: every box the census must name. `n` is the looks made. */
const censusRows = (n) => ({
  'a tooltip shown 400 ms after focus or hover, named by no layer': can('div#button-late "Shown late"'),
  'a tooltip on hover over a plain span, named by no layer': can('div#button-span-tip "Shown on the span"'),
  'a dialog never opened, named by no layer': can('dialog#button-dlg "Never opened"'),
  'a box with popover made and gone again between looks': can('div#button-made "Made on focus"'),
  'a box given popover and losing it again between looks': can('div#button-plain "Given popover"'),
  'a box in a shadow root attached after its host is in the page, gone before the next look': can('div#button-in-root "In a late root"'),
  'a dialog in a shadow root attached late inside another late root': can('dialog#button-in-inner "In a root in a late root"'),
  "a box in a shadow root attached by a frame's attachShadow": can('div#button-by-frame "By a frame"'),
  'a box parsed by setHTMLUnsafe from markup that declares no shadow root': can('div#button-parsed "Parsed from markup"'),
  'a frame in the page, refused by name': skinsSay(new RegExp(esc(FRAME('iframe#button-frame ""')))),
  "a box made as the page loads and gone before the check's first look": can('div#button-at-load "Made at load"'),
  'the looks were made': () => n > 0,
})
/** The rows of the four top-layer runs, by run, as their cases hold them. */
export const TOP_LAYER_ROWS = { popover: Object.keys(popoverRows()), unnamed: Object.keys(unnamedRows()), hint: Object.keys(hintRows()), census: Object.keys(censusRows()) }
// Each top-layer case is `layers`: it opens its boxes by real input (a click, a hover, a Tab) or holds a refusal,
// and runs in the selftest's rest job by its one rule (check/jobs.mjs).
// Breaks planted where a reading needs less than every capture: in the menu's stage, which draws no graphic, read
// with its list open. A graphic the reading does not count (a CSS background image, one loaded from a URL) and a
// list that is see-through (no fill, a fill half see-through, an opacity under 1, or no fill in one skin alone) are
// each red, by name, at the item they break.
const MENU_BOX = '#menu-page-content'
const OPEN = `on base with ${MENU_BOX} open: `
const menuLight = (p, l) => p?.parts?.menu?.lights?.[l]
const menuReasons = (p, l) => menuLight(p, l)?.fails ?? [menuLight(p, l)?.detail ?? '']
const menuSays = (l, re) => (p) => !menuLight(p, l)?.pass && menuReasons(p, l).some((f) => re.test(f))
const menuBoth = (re) => (p) => menuSays('skins', re)(p) && menuSays('schemes', re)(p)
/** A text-only item that draws a fill under 3:1 against the ground of the open list: what is behind the list when
    the list is see-through. */
const FAINT = (id) => `#${id} { background-color: color-mix(in srgb, var(--ui-background) 85%, var(--ui-foreground)); }`
const faintAt = (id, label) => new RegExp(`${esc(OPEN)}text-only ui-menu-item#${id} "${label}" draws its fill at [\\d.]+:1; drop it or meet 3:1$`)
/** A solid black picture loaded from a URL: no element of the reading counts it as a graphic. */
const BLACK = `url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='4' height='4'%3E%3Crect width='4' height='4' fill='%23000'/%3E%3C/svg%3E")`
// The skin whose list alone is see-through in the third run: not the first, so the run reads skins on both sides.
const CLEAR_SKIN = skinNames(readFileSync(tokensPath, 'utf8'))[1]
/** What the readings of one run left out (reading.mjs `skipped`), counted from the run's plant on. */
const since0 = { ...skipped }
const skipsFrom = () => Object.assign(since0, skipped)
const skipsNow = () => Object.fromEntries(Object.keys(skipped).map((k) => [k, skipped[k] - since0[k]]))
const said = (s) => (console.log(`    readings: ${s.readings}, ${s.layer} with the list open; no capture with every graphic unpainted in ${s.graphics}; no capture behind the list in ${s.under}`), s)
const skipRows = {
  missed: {
    'every reading took no capture with every graphic unpainted, and every reading with the list open none behind it': () => {
      const s = said(skipsNow())
      return s.layer === VIEWS && s.graphics === s.readings && s.under === s.layer
    },
    'a CSS background image in the text colour under an item, which no reading counts as a graphic: its label does not draw': menuBoth(new RegExp(`${esc(OPEN)}(text |graphic |label )?${DRAWN} at ui-menu-item#menu-page-rename "Rename"`)),
    'a black picture loaded from a URL under an item, which no reading counts as a graphic: its label does not draw in light': menuSays('skins', new RegExp(`${esc(OPEN)}(text |graphic |label )?${DRAWN} at ui-menu-item#menu-page-archive "Archive"`)),
    'a list at opacity 0.9 over a faint item fill: the fill is under 3:1 against the list': menuBoth(faintAt('menu-page-duplicate', 'Duplicate')),
  },
  clear: {
    'every reading with the list open took the capture behind it': () => {
      const s = said(skipsNow())
      return s.layer === VIEWS && s.under === 0
    },
    'a list with no fill in light and a fill half see-through in dark, over a faint item fill: the fill is under 3:1 against what the page draws behind the list': menuBoth(faintAt('menu-page-duplicate', 'Duplicate')),
  },
  oneSkin: {
    [`the readings with the list open took the capture behind it in ${CLEAR_SKIN}'s two views alone`]: () => {
      const s = said(skipsNow())
      return s.layer === VIEWS && s.under === VIEWS - 2
    },
    [`a list with no fill in ${CLEAR_SKIN} alone, over a faint item fill there: the fill is under 3:1 in both of its views`]: menuBoth(new RegExp(`^${CLEAR_SKIN} (light|dark) ${esc(OPEN)}text-only ui-menu-item#menu-page-duplicate`)),
    'and in no view of another skin': (p) => ['skins', 'schemes'].every((l) => menuReasons(p, l).filter((f) => faintAt('menu-page-duplicate', 'Duplicate').test(f)).every((f) => f.startsWith(`${CLEAR_SKIN} `))),
  },
}
export const LAYER_CASES = [
  {
    name: 'top layer: a named popover is read open, in every view',
    only: ['skins'],
    layers: true,
    plant: all(withPopover, (d) => named(d, [LAYER])),
    css: BOXES_CSS,
    expect: (p, ...rest) => each(popoverRows(measured(p)))(p, ...rest),
  },
  {
    name: 'top layer: a box open from the start and a tooltip open only at a Tab stop, named by no layer, fail by name; a named box that opens late fails by name',
    only: ['skins'],
    layers: true,
    plant: all(
      (d) => appendFileSync(join(d, 'example.html'), MORE),
      (d) => inDemo(d, BOXES_JS),
      (d) => named(d, [SLOW]),
    ),
    css: BOXES_CSS,
    expect: each(unnamedRows()),
  },
  {
    name: 'top layer: a named hover hint is read open, in every view',
    only: ['skins'],
    layers: true,
    plant: all(
      (d) => appendFileSync(join(d, 'example.html'), MORE),
      (d) => inDemo(d, HINT_JS),
      (d) => named(d, [HINT]),
    ),
    css: BOXES_CSS,
    expect: (p, ...rest) => each(hintRows(measured(p)))(p, ...rest),
  },
  // Its own run, with no layer named and no sheet of its own: the census names boxes that never open while the check
  // looks, so it reads no layer open.
  {
    name: 'top layer: boxes no layer names that never open while the check looks fail by name, wherever they come from: late, made and gone, in a late shadow root, by a frame, parsed from markup, or at load',
    only: ['skins'],
    layers: true,
    plant: all(
      () => Object.assign(since, looks),
      (d) => appendFileSync(join(d, 'example.html'), MORE),
      (d) => inDemo(d, [BOXES_JS, CENSUS_JS].join('\n')),
    ),
    expect: (p, ...rest) => {
      const n = looks.n - since.n
      const s = (looks.ms - since.ms) / 1000
      console.log(`    looks for a box no layer names: ${n} in ${s.toFixed(1)} s, ${n ? ((s * 1000) / n).toFixed(1) : 0} ms each`)
      return each(censusRows(n))(p, ...rest)
    },
  },
  // Its own run: were either call let through, it would take the page away and every other row with it. The first
  // focus makes three pages the check did not open, in three ways, and calls window.open: each page is refused, once.
  {
    name: "top layer: what would take the page out of the census's sight is refused by name: a page the check did not open, window.open, markup written into the parsed page (document.write), and markup that declares a shadow root (setHTMLUnsafe, setHTML, parseHTMLUnsafe, parseHTML)",
    only: ['skins'],
    layers: true,
    plant: (d) => inDemo(d, "root.querySelector('#button-primary').addEventListener('focus', () => { const a = document.createElement('a'); a.href = 'about:blank'; document.body.append(a); a.target = '_blank'; a.rel = 'opener'; a.click(); a.removeAttribute('target'); a.removeAttribute('rel'); for (const init of [{ shiftKey: true }, { button: 1 }]) a.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ...init })); a.remove(); window.open(''); document.write('<p>Written late</p>'); const declared = '<div><template shadowrootmode=\"open\"><div id=\"button-declared\" popover=\"manual\">Declared</div></template></div>'; const host = document.createElement('div'); root.append(host); host.setHTMLUnsafe(declared); document.body.append(...Document.parseHTMLUnsafe(declared).body.childNodes); class Clear extends HTMLElement { connectedCallback() { const select = document.evaluate('.//select', this, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue; if (select) select[0] = null } }; Object.freeze(Clear.prototype); customElements.define('x-clear', Clear); const keep = { sanitizer: { removeElements: [] } }; const holder = document.createElement('div'); root.prepend(holder); root.firstChild.setHTML('<div><template shadowrootmode=open><x-clear><select><option id=button-safe-option ' + 'sty' + 'le' + '=\"color:red\">Cleared</option></select></x-clear></template></div>', keep); document.body.append(...Document.parseHTML(declared, keep).body.childNodes) }, { once: true })"),
    expect: each({
      'window.open, refused by name': skinsSay(new RegExp(esc(REFUSED['window.open']))),
      'every page the check did not open, refused by name, once each': (p) => {
        const n = (s) => reasons(p, 'skins').filter((f) => f.includes(s)).length
        console.log(`    pages the check did not open, refused: ${n(REFUSED.page)} of the 3 made`)
        return n(REFUSED.page) === 3
      },
      'document.write into the parsed page, refused by name': skinsSay(new RegExp(esc(REFUSED['document.write']))),
      'setHTMLUnsafe given markup that declares a shadow root, refused by name': skinsSay(new RegExp(esc(REFUSED.setHTMLUnsafe))),
      'parseHTMLUnsafe given markup that declares a shadow root, refused by name': skinsSay(new RegExp(esc(REFUSED.parseHTMLUnsafe))),
      'setHTML given markup that declares a shadow root, refused by name, even with a frozen element in it that clears a styled option': skinsSay(new RegExp(esc(REFUSED.setHTML))),
      'parseHTML given markup that declares a shadow root, refused by name': skinsSay(new RegExp(esc(REFUSED.parseHTML))),
      'no refused call parsed its markup': (p) => !reasons(p, 'skins').some((f) => f.includes('button-declared')),
    }),
  },
  {
    name: 'skipped captures: in the menu with its list open, a graphic no reading counts, a CSS background image or a picture loaded from a URL, and a list at opacity under 1, are each red by name',
    part: 'menu',
    only: ['skins'],
    layers: true,
    skippedCapture: true,
    plant: skipsFrom,
    css: [
      // An item is a knit box, whose corner is drawn in background layers of its own (base.css); the plant names its own size and
      // place so it covers the item whatever those are.
      '#menu-page-rename { background-image: linear-gradient(currentColor, currentColor); background-size: 100% 100%; background-position: 0 0; }',
      `#menu-page-archive { background-image: ${BLACK}; background-size: 100% 100%; }`,
      `${MENU_BOX} { opacity: 0.9; }`,
      FAINT('menu-page-duplicate'),
    ].join('\n'),
    expect: (p, ...rest) => each(skipRows.missed)(p, ...rest),
  },
  {
    name: 'skipped captures: in the menu, a list with no fill or a fill half see-through, over a faint item fill, is red by name against what the page draws behind it',
    part: 'menu',
    only: ['skins'],
    layers: true,
    skippedCapture: true,
    plant: skipsFrom,
    css: [
      `html[data-color-scheme="light"] ${MENU_BOX} { background-color: transparent; }`,
      `html[data-color-scheme="dark"] ${MENU_BOX} { background-color: color-mix(in srgb, var(--ui-background) 50%, transparent); }`,
      FAINT('menu-page-duplicate'),
    ].join('\n'),
    expect: (p, ...rest) => each(skipRows.clear)(p, ...rest),
  },
  {
    name: 'skipped captures: in the menu, a list with no fill in one skin alone, over a faint item fill there, is red by name in that skin and no other',
    part: 'menu',
    only: ['skins'],
    layers: true,
    skippedCapture: true,
    plant: skipsFrom,
    css: [`html[data-skin="${CLEAR_SKIN}"] ${MENU_BOX} { background-color: transparent; }`, `html[data-skin="${CLEAR_SKIN}"] ${FAINT('menu-page-duplicate')}`].join('\n'),
    expect: (p, ...rest) => each(skipRows.oneSkin)(p, ...rest),
  },
  {
    name: "top layer: the part's context holds the check's own two pages and no other, known by identity",
    direct: ownTwoPages,
  },
  {
    name: 'the same box over two grounds of the page reads two ways: the ground is what is behind it, not its parent',
    direct: overTwoGrounds,
  },
  {
    name: 'skipped captures: a capture the reading needs, skipped by a wrong answer, is red by name and never green: the one behind a box with no fill, and the one with every graphic unpainted',
    direct: wrongSkips,
  },
  {
    name: 'a ground that cannot be read: a highlighted row and a plain button on it are each red by name and never green',
    direct: unreadGround,
  },
  {
    name: 'a Tab stop whose ground cannot be read: its ring is red on the focus light by name, never left unmeasured',
    direct: unreadStop,
  },
]
