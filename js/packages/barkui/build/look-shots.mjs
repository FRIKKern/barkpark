// node build/look-shots.mjs [dir]: the pictures of the page build/look-page.mjs writes, into dir (dist/look/pictures).
//   <look>-<width>-<scheme>.png           the whole page, at rest: both looks, 1440 and 390 wide, light and dark
//   <look>-<width>-<scheme>-menu.png      the same with its menu open and the keys on a row; -popover.png, its popover
//   pair-<width>-<scheme>.png             the two looks side by side, clean first
//   nested-<width>-<scheme>.png           each look inside the other, three deep
// It takes no picture of a page that is not what it says: a face that has not loaded, a part that is not there or not
// drawn, a control in the other look, or a wrong height stops it by name, with exit code 1.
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
/** How high each control stands, for a pointer; under a finger every one of them, in both looks, is 44px and no other. */
const HIGH = {
  clean: { button: 28, 'button lg': 36, 'menu-trigger': 28, 'popover-trigger': 28, 'segmented-control-item': 28, toggle: 28, 'toolbar-button': 28, input: 28 },
  retro: { button: 36, 'button lg': 44, 'menu-trigger': 36, 'popover-trigger': 36, 'segmented-control-item': 30, toggle: 30, 'toolbar-button': 30, input: 36 },
}
const FINGER = 44
const TAGS = ['ui-button', 'ui-segmented-control', 'ui-field', 'ui-input', 'ui-menu', 'ui-popover', 'ui-toolbar', 'ui-toggle']
const READY_MS = 15000
const REST_MS = 5000

/** What is wrong with the page as it stands, as plain lines; none when it may be pictured. Runs in the page. */
function wrongOn({ faces, slots, tags, nested, highs, touch }) {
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
  let read = 0
  for (const slot of Object.keys(highs.clean).filter((name) => !name.includes(' '))) for (const el of document.querySelectorAll(`[data-slot="${slot}"]`)) {
    if (!shown(el)) continue
    if (slot === 'button') read++
    const look = el.closest('[data-look]').getAttribute('data-look')
    const s = getComputedStyle(el)
    const who = `the ${look} ${slot} "${el.textContent.trim() || el.value || el.id}"`
    if (!/^"?Geist"?,/.test(s.fontFamily)) wrong.push(`${who} is set in ${s.fontFamily}`)
    const cut = s.clipPath !== 'none'
    if (cut !== (look === 'retro')) wrong.push(`${who} ${cut ? 'has' : 'has not'} the knit corner`)
    const high = finger ? touch : highs[look][el.getAttribute('data-size') === 'lg' ? `${slot} lg` : slot]
    if (!(Math.abs(parseFloat(s.height) - high) <= 0.5)) wrong.push(`${who} is ${s.height} high, not ${high}px`)
  }
  if (read < (nested ? 12 : 5)) wrong.push(`only ${read} buttons are drawn`)
  if (document.documentElement.scrollWidth > innerWidth) wrong.push(`the page is ${document.documentElement.scrollWidth}px wide in a window of ${innerWidth}`)
  return wrong
}

async function open(browser, name, width, scheme) {
  const context = await browser.newContext({ ...WIDTHS[width], colorScheme: scheme })
  const page = await context.newPage()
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
  const wrong = [...said, ...(await page.evaluate(wrongOn, { faces: FACES, slots: name === 'nested' ? SLOTS.filter((s) => !/popover|error/.test(s)) : SLOTS, tags: TAGS, nested: name === 'nested', highs: HIGH, touch: FINGER }))]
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
  const { width } = page.viewportSize()
  if (!box || box.x < 0 || box.x + box.width > width) throw new Error(`no picture of ${where}: the ${slot} stands outside the window`)
  await page.waitForTimeout(400) // past the ring's 120 ms and the spring's landing
}

const dir = resolve(process.argv[2] ?? join(lookDir, 'pictures'))
assertBrowserAllowed()
await buildLookPages()
mkdirSync(dir, { recursive: true })
const taken = []
// The library leaves the sandbox off unless it is asked for. LOOK_SHOTS_CHANNEL=chrome takes the machine's own Chrome.
const browser = await chromium.launch({ chromiumSandbox: true, channel: process.env.LOOK_SHOTS_CHANNEL || undefined })
try {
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
  await browser.close()
}
const want = Object.keys(WIDTHS).length * SCHEMES.length * (LOOKS.length * 3 + 2)
if (!process.exitCode && taken.length !== want) {
  console.error(`look-shots: ${taken.length} pictures, not ${want}`)
  process.exitCode = 1
}
console.log(`look-shots: ${taken.length} of ${want} pictures in ${dir}`)
