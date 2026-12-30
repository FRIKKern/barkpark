// node build/look-shots.mjs [dir]: the pictures of the page build/look-page.mjs writes, into dir (dist/look/pictures).
//   <look>-<width>-<scheme>.png           the whole page, at rest: both looks, 1440 and 390 wide, light and dark
//   <look>-<width>-<scheme>-menu.png      the same with its menu open and the keys on a row; -popover.png, its popover
//   pair-<width>-<scheme>.png             the two looks side by side, clean first
//   nested-<width>-<scheme>.png           each look inside the other, three deep
// It takes no picture of a page that is not what it says: a face that has not loaded, a part that is not there or not
// drawn, a control in the other look, a wrong height, or a word that its box cuts stops it by name, with exit code 1.
// Before any of them it measures the retro look's lines on the screen: at 1, 1.25, 1.5, 1.75 and 2 pixels to the px, with the
// page moved by quarters of one, each line is one whole number of pixels on all four sides, with nothing paler beside it.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { chromium } from 'playwright'
import { assertBrowserAllowed } from '../../../../tooling/chrome/no-browser.mjs'
import { buildLookPages, lookDir, LOOKS } from './look-page.mjs'

const WIDTHS = { 1440: { viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 }, 390: { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true } }
const SCHEMES = ['light', 'dark']
const FACES = ['Geist', 'Geist Mono']
const SLOTS = ['button', 'segmented-control', 'segmented-control-item', 'field', 'field-label', 'input', 'field-error', 'menu-trigger', 'popover-trigger', 'toolbar', 'toggle', 'toolbar-button', 'toolbar-separator']
/** How high each control stands, for a pointer; under a finger 44px in both looks, but for DRAWN below. */
const HIGH = {
  clean: { button: 28, 'button lg': 36, 'menu-trigger': 28, 'popover-trigger': 28, 'segmented-control-item': 28, toggle: 28, 'toolbar-button': 28, input: 28 },
  retro: { button: 36, 'button lg': 44, 'menu-trigger': 36, 'popover-trigger': 36, 'segmented-control-item': 30, toggle: 30, 'toolbar-button': 30, input: 36, 'segmented-control': 36, toolbar: 36 },
}
const FINGER = 44
/** Under a finger a retro choice and a retro tool are drawn 38px high in a box of 44, and pressed at 44. */
const DRAWN = 38
const IN_A_BOX = ['segmented-control-item', 'toggle', 'toolbar-button']
const TAGS = ['ui-button', 'ui-segmented-control', 'ui-field', 'ui-input', 'ui-menu', 'ui-popover', 'ui-toolbar', 'ui-toggle']
const READY_MS = 15000
const REST_MS = 5000

/** What is wrong with the page as it stands, as plain lines; none when it may be pictured. Runs in the page. */
function wrongOn({ faces, slots, tags, nested, highs, touch, drawn, inABox }) {
  const wrong = []
  const shown = (el) => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 && el.checkVisibility() }
  for (const face of faces) {
    const own = [...document.fonts].filter((f) => f.family.replace(/["']/g, '') === face)
    if (!own.length) wrong.push(`the face ${face} is not on the page`)
    else if (!own.some((f) => f.status === 'loaded')) wrong.push(`the face ${face} is ${own.map((f) => f.status).join(', ')}, not loaded`)
  }
  for (const tag of tags) if (!customElements.get(tag)) wrong.push(`<${tag}> is not defined`)
  for (const slot of slots) {
    const all = [...document.querySelectorAll(`[data-slot="${slot}"]`)]
    if (!all.some(shown)) wrong.push(`no ${slot} is drawn (${all.length} on the page)`)
  }
  const finger = matchMedia('(pointer: coarse)').matches
  // Between whole scales the browser rounds a scroll width and a client width each for itself.
  const slack = Number.isInteger(devicePixelRatio) ? 0 : 1
  let read = 0
  for (const slot of Object.keys(highs.retro).filter((name) => !name.includes(' '))) for (const el of document.querySelectorAll(`[data-slot="${slot}"]`)) {
    if (!shown(el)) continue
    if (slot === 'button') read++
    const look = el.closest('[data-look]').getAttribute('data-look')
    const own = highs[look][el.getAttribute('data-size') === 'lg' ? `${slot} lg` : slot]
    if (own === undefined) continue
    const s = getComputedStyle(el)
    const who = `the ${look} ${slot} "${el.textContent.trim().replace(/\s+/g, ' ') || el.value || el.id}"`
    const box = slot === 'toolbar' || slot === 'segmented-control'
    if (!box && !/^"?Geist"?,/.test(s.fontFamily)) wrong.push(`${who} is set in ${s.fontFamily}`)
    // Three rectangles for the fill, three for the line and three under both, with nothing else that could fill a corner.
    const stitched = s.backgroundImage.split('linear-gradient(').length === 10
    if (stitched !== (look === 'retro')) wrong.push(`${who} ${stitched ? 'has' : 'has not'} the stitched box`)
    if (stitched && [s.borderTopColor, s.backgroundColor].some((c) => c !== 'rgba(0, 0, 0, 0)')) wrong.push(`${who} has its corners filled: a border of ${s.borderTopColor} on ${s.backgroundColor}`)
    if (s.maskImage !== 'none' || s.clipPath !== 'none') wrong.push(`${who} is cut by a mask or a clip-path, and its steps are pale between whole scales`)
    const held = inABox.includes(slot)
    const high = !finger ? own : look === 'retro' && held ? drawn : touch
    // On more than one line a box is as many times 44 under a finger.
    // A border is a whole number of pixels, so between whole scales it is less than 1px, and a box round others is lower by two.
    const whole = parseFloat(s.height) + (box ? 2 * (1 - parseFloat(s.borderTopWidth)) : 0)
    const got = box && finger ? whole / Math.max(1, Math.round(whole / touch)) : whole
    if (!(Math.abs(got - high) <= 0.5)) wrong.push(`${who} is ${s.height} high, not ${high}px`)
    if (!held) continue
    if (el.scrollWidth > el.clientWidth + slack) wrong.push(`${who} cuts its word: ${el.scrollWidth}px in ${el.clientWidth}`)
    const [r, round] = [el, el.closest('[data-slot="toolbar"], [data-slot="segmented-control"]')].map((e) => e.getBoundingClientRect())
    if (r.left < round.left - 0.5 || r.right > round.right + 0.5) wrong.push(`${who} stands outside the box round it`)
    if (!finger || look !== 'retro') continue
    // Pressed at 44: a point 21px over the middle and one 21px under it are still its own.
    const from = [scrollX, scrollY]
    el.scrollIntoView({ block: 'center', behavior: 'instant' })
    const at = el.getBoundingClientRect()
    for (const off of [-21, 21]) {
      const hit = document.elementFromPoint(at.left + at.width / 2, at.top + at.height / 2 + off)
      if (!hit || !el.contains(hit)) wrong.push(`${who} is not pressed ${Math.abs(off)}px ${off < 0 ? 'over' : 'under'} its middle`)
    }
    scrollTo({ left: from[0], top: from[1], behavior: 'instant' })
  }
  if (read < (nested ? 12 : 5)) wrong.push(`only ${read} buttons are drawn`)
  if (document.documentElement.scrollWidth > innerWidth + slack) wrong.push(`the page is ${document.documentElement.scrollWidth}px wide in a window of ${innerWidth}`)
  return wrong
}

/** Makes a real window as wide as asked. A viewport would do it too, but then the page is laid out at 1 and enlarged. */
async function windowOf(page, width) {
  const cdp = await page.context().newCDPSession(page)
  const { windowId } = await cdp.send('Browser.getWindowForTarget')
  await cdp.send('Browser.setWindowBounds', { windowId, bounds: { width, height: 1000 } })
  await cdp.detach()
}

async function open(browser, name, width, scheme, more = {}) {
  const context = await browser.newContext({ ...WIDTHS[width], ...more, colorScheme: scheme })
  const page = await context.newPage()
  if (more.viewport === null) await windowOf(page, WIDTHS[width].viewport.width)
  const said = []
  page.on('pageerror', (e) => said.push(`an error: ${e.message}`))
  page.on('requestfailed', (r) => said.push(`not loaded: ${r.url().split('/').at(-1)}`))
  await page.goto(pathToFileURL(join(lookDir, `${name}.html`)).href)
  const where = `${name}, ${width}, ${scheme}`
  await page.waitForSelector('html[data-ready], html[data-failed]', { timeout: READY_MS }).catch(() => said.push(`not ready within ${READY_MS} ms`))
  // What moves when the page opens is waited for, but not for ever.
  const rest = await page.evaluate(async (ms) => {
    const frame = () => new Promise((done) => requestAnimationFrame(done))
    await frame()
    await frame()
    const still = Promise.all(document.getAnimations().filter((a) => Number.isFinite(a.effect?.getComputedTiming().endTime)).map((a) => a.finished.catch(() => {}))).then(() => true)
    const done = await Promise.race([still, new Promise((give) => setTimeout(() => give(false), ms))])
    await frame()
    return done
  }, REST_MS)
  if (!rest) said.push(`something still moves after ${REST_MS} ms`)
  const failed = await page.getAttribute('html', 'data-failed')
  if (failed) said.push(`a face failed: ${failed}`)
  const wrong = [...said, ...(await page.evaluate(wrongOn, { faces: FACES, slots: name === 'nested' ? SLOTS.filter((s) => !/popover|error/.test(s)) : SLOTS, tags: TAGS, nested: name === 'nested', highs: HIGH, touch: FINGER, drawn: DRAWN, inABox: IN_A_BOX }))]
  if (wrong.length) throw new Error(`no picture of ${where}:\n  ${wrong.join('\n  ')}`)
  return { page, context, where, said }
}

const boxOpen = async (page, where, slot, trigger, byKeys) => {
  if (byKeys) {
    await page.focus(trigger)
    await page.keyboard.press('Enter')
  } else await page.click(trigger)
  const layer = page.locator(`[data-slot="${slot}"][data-open]`)
  await layer.waitFor({ state: 'visible', timeout: 5000 }).catch(() => { throw new Error(`no picture of ${where}: the ${slot} did not open`) })
  if (byKeys) await page.keyboard.press('ArrowDown')
  const box = await layer.boundingBox()
  const { width } = page.viewportSize() ?? { width: await page.evaluate(() => innerWidth) }
  if (!box || box.x < 0 || box.x + box.width > width) throw new Error(`no picture of ${where}: the ${slot} stands outside the window`)
  await page.waitForTimeout(400) // past the ring's 120 ms and the spring's landing
}

// ---------- the lines, measured on the screen ----------
// Chrome is told that its screen has so many pixels to the px, and its window is pictured as it is. Playwright's own
// deviceScaleFactor lays the page out at 1 and enlarges it, so between whole scales every line would be uneven, a plain
// border's too; the pictures below are taken at 2, where that is the same.
const SCALES = [1, 1.25, 1.5, 1.75, 2]
const SHIFTS = [0, 0.25, 0.5, 0.75]
/** The boxes with a line of their own that stand whole in the window, where each stands, and the colours of its line and its
    fill. A hidden box draws none: the sliding piece of a choice lies hidden under the chosen one. Runs in the page. */
const linesOn = (panels) => {
  const PANEL = '[data-slot="menu-content"], [data-slot="popover-content"]'
  // The fill's three rectangles come first and the line's three after them, whether anything lies under or not.
  const layers = (el) => getComputedStyle(el).backgroundImage.split('linear-gradient(').slice(1).map((l) => /^rgba?\([^)]*\)/.exec(l)?.[0] ?? '')
  const all = panels ? document.querySelectorAll('[data-slot="menu-content"][data-open], [data-slot="popover-content"][data-open]') : [...document.querySelectorAll('[data-slot], .lp-side a[aria-current]')].filter((el) => !el.closest(PANEL))
  return [...all].map((el, id) => {
    const r = el.getBoundingClientRect()
    const [fill, , , line] = layers(el)
    const [red, green, blue, alpha = 1] = (line ?? '').match(/[\d.]+/g)?.map(Number) ?? [0, 0, 0, 0]
    const inside = r.left >= 4 && r.top >= 4 && r.right <= innerWidth - 4 && r.bottom <= innerHeight - 4
    return { id, who: `${el.dataset.slot ?? 'the chosen row'} "${el.textContent.trim().replace(/\s+/g, ' ').slice(0, 24) || el.value || el.id}"`, line: [red, green, blue], alpha, box: [r.left, r.top, r.right, r.bottom], filled: fill === line, seen: r.width > 0 && el.checkVisibility({ visibilityProperty: true }) && inside }
  }).filter((b) => b.seen && b.alpha === 1)
}
/** Each side of each box read from the outside in, 6px from the corner: the ground, then the line in its own colour for
    exactly `thick` pixels, and then something else, unless the box is filled in that colour, and as much of it on the first
    pixel as on the next. Runs in an empty page. */
const uneven = async ({ png, boxes, scale, thick, wide }) => {
  const image = new Image()
  image.src = `data:image/png;base64,${png}`
  await image.decode()
  if (Math.abs(image.naturalWidth - wide * scale) > 1.5) return [`the picture is ${image.naturalWidth} pixels wide, not ${wide} times ${scale}`]
  const canvas = Object.assign(document.createElement('canvas'), { width: image.naturalWidth, height: image.naturalHeight })
  const pen = canvas.getContext('2d', { willReadFrequently: true })
  pen.drawImage(image, 0, 0)
  const wrong = []
  for (const { who, line, box, filled } of boxes) {
    const [left, top, right, bottom] = box.map((n) => Math.round(n * scale))
    const [x, y] = [box[0], box[1]].map((n) => Math.round((n + 6) * scale))
    // Two pixels outside, where every box of the page has its ground, and as far in as a line and two more.
    const steps = Array.from({ length: thick + 5 }, (_, i) => i - 2)
    const sides = { left: steps.map((i) => [left + i, y]), right: steps.map((i) => [right - 1 - i, y]), top: steps.map((i) => [x, top + i]), bottom: steps.map((i) => [x, bottom - 1 - i]) }
    for (const [side, points] of Object.entries(sides)) {
      const read = points.map(([px, py]) => [...pen.getImageData(px, py, 1, 1).data].slice(0, 3).join(' '))
      const from = read.findIndex((c) => c !== read[0])
      const run = from < 0 ? [] : read.slice(from, from + thick)
      const [first, next = first] = read.slice(from + thick)
      if (run.length !== thick || run.some((c) => c !== line.join(' ')) || (!filled && first === line.join(' ')) || first !== next) wrong.push(`${who}, ${side}: ${read.join(' | ')}, not ${thick} of ${line.join(' ')}`)
    }
  }
  return wrong
}
/** Reads the lines of the retro page at one scale, wherever the page stands, and gives back what is wrong with them. */
async function measureLines(scale) {
  const browser = await launch([`--force-device-scale-factor=${scale}`])
  try {
    const { page, context } = await open(browser, 'retro', 1440, 'light', { viewport: null, deviceScaleFactor: undefined })
    const ratio = await page.evaluate(() => devicePixelRatio)
    if (Math.abs(ratio - scale) > 0.001) throw new Error(`the lines at ${scale}: the screen says ${ratio} pixels to the px`)
    const reader = await context.newPage()
    await page.bringToFront()
    const cdp = await context.newCDPSession(page)
    const thick = Math.floor(scale)
    const wrong = []
    let read = 0
    /** The boxes in the window that are not read yet. */
    const inWindow = async (at, panels, done) => {
      const boxes = (await page.evaluate(linesOn, panels)).filter((b) => !done.has(b.id))
      if (!boxes.length) return
      const { data: png } = await cdp.send('Page.captureScreenshot', { format: 'png' })
      const wide = await page.evaluate(() => innerWidth)
      wrong.push(...(await reader.evaluate(uneven, { png, boxes, scale, thick, wide })).map((w) => `${at}: ${w}`))
      for (const b of boxes) done.add(b.id)
    }
    const measure = async (at, panels, least) => {
      const done = new Set()
      for (let n = 0, end = false; !end; n++) {
        end = await page.evaluate(async (step) => {
          scrollTo({ top: step * Math.max(200, innerHeight - 160), behavior: 'instant' })
          await new Promise((go) => requestAnimationFrame(() => requestAnimationFrame(go)))
          return scrollY + innerHeight >= document.documentElement.scrollHeight - 1
        }, n)
        if (panels) end = true
        await inWindow(at, panels, done)
      }
      if (done.size < least) throw new Error(`the lines at ${scale}: only ${done.size} boxes to read ${at}`)
      read += done.size * 4
      await page.evaluate(() => scrollTo({ top: 0, behavior: 'instant' }))
    }
    for (const shift of SHIFTS) {
      await page.evaluate((px) => { document.body.style.paddingInlineStart = `calc(2.5rem + ${px}px)`; document.body.style.paddingBlockStart = `calc(2.5rem + ${px}px)` }, shift)
      await measure(`moved ${shift}px`, false, 15)
    }
    await boxOpen(page, 'the lines', 'menu-content', '#lp-guides-trigger', true)
    await measure('with the menu open', true, 1)
    await page.keyboard.press('Escape')
    await page.locator('[data-slot="menu-content"][data-open]').waitFor({ state: 'hidden', timeout: 5000 })
    await boxOpen(page, 'the lines', 'popover-content', '#lp-connect-trigger', false)
    await measure('with the popover open', true, 1)
    console.log(`look-shots: ${read} sides read at ${scale} pixels to the px, ${wrong.length ? `${wrong.length} uneven` : `every line ${thick} and whole`}`)
    return wrong.map((w) => `${scale}, ${w}`)
  } finally {
    await browser.close()
  }
}

const dir = resolve(process.argv[2] ?? join(lookDir, 'pictures'))
assertBrowserAllowed()
await buildLookPages()
mkdirSync(dir, { recursive: true })
const taken = []
// The library leaves the sandbox off unless it is asked for. LOOK_SHOTS_CHANNEL=chrome takes the machine's own Chrome.
const launch = (args = []) => chromium.launch({ chromiumSandbox: true, channel: process.env.LOOK_SHOTS_CHANNEL || undefined, args })
let browser
try {
  // Every scale is read before the first red one stops the pictures.
  const wrong = []
  for (const scale of SCALES) wrong.push(...(await measureLines(scale)))
  if (wrong.length) throw new Error(`lines of uneven thickness, by pixels to the px:\n  ${wrong.join('\n  ')}`)
  browser = await launch()
  for (const width of Object.keys(WIDTHS)) for (const scheme of SCHEMES) {
    const pair = []
    for (const look of LOOKS) {
      const { page, context, where, said } = await open(browser, look, width, scheme)
      const save = async (name, options) => {
        const png = await page.screenshot({ path: join(dir, `${name}.png`), ...options })
        taken.push(`${name}.png`)
        return png
      }
      const at = `${look}-${width}-${scheme}`
      pair.push((await save(at, { fullPage: true })).toString('base64'))
      await boxOpen(page, where, 'menu-content', '#lp-guides-trigger', true)
      await save(`${at}-menu`)
      await page.keyboard.press('Escape')
      await page.locator('[data-slot="menu-content"][data-open]').waitFor({ state: 'hidden', timeout: 5000 })
      await boxOpen(page, where, 'popover-content', '#lp-connect-trigger', false)
      await save(`${at}-popover`)
      if (said.length) throw new Error(`the page ${where} said: ${said.join('; ')}`)
      await context.close()
    }
    const sheet = await browser.newPage({ deviceScaleFactor: 1 })
    await sheet.setContent(`<body style="margin:0;padding:32px;display:inline-flex;align-items:flex-start;gap:32px;background:${scheme === 'dark' ? '#000' : '#bbb'}">${pair.map((png) => `<img src="data:image/png;base64,${png}">`).join('')}</body>`)
    await sheet.waitForFunction(() => [...document.images].length === 2 && [...document.images].every((i) => i.complete && i.naturalWidth > 0))
    writeFileSync(join(dir, `pair-${width}-${scheme}.png`), await sheet.locator('body').screenshot())
    taken.push(`pair-${width}-${scheme}.png`)
    await sheet.close()

    const { page, context } = await open(browser, 'nested', width, scheme)
    await page.screenshot({ path: join(dir, `nested-${width}-${scheme}.png`), fullPage: true })
    taken.push(`nested-${width}-${scheme}.png`)
    await context.close()
  }
} catch (e) {
  console.error(`look-shots: ${e.message}`)
  process.exitCode = 1
} finally {
  await browser?.close()
}
const want = Object.keys(WIDTHS).length * SCHEMES.length * (LOOKS.length * 3 + 2)
if (!process.exitCode && taken.length !== want) {
  console.error(`look-shots: ${taken.length} pictures, not ${want}`)
  process.exitCode = 1
}
console.log(`look-shots: ${taken.length} of ${want} pictures in ${dir}`)
