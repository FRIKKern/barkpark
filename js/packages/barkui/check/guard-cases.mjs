// The selftest's cases for UI SDK's own sheets (check/guard.mjs UI_SDK_SHEETS): a UI SDK tooltip woken by a press
// step after the page was read grows UI SDK's reset sheet, and that passes; a rule the page writes into that sheet,
// or a sheet of the page's own in UI SDK's form with one value changed, fails by the sheet's name; and a reset UI SDK
// puts off to an idle moment that comes after the page is ready is waited for, by the baseline and the first read.
import { appendFileSync, cpSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { launch } from './acts.mjs'
import { assertStyles } from './guard.mjs'
import { all, each, edit, failedSay, inDemo, lights } from './plants.mjs'
import { open, styleBaseline } from './proofs.mjs'

const row = (d, html) => appendFileSync(join(d, 'example.html'), `<div data-demo-row>\n<span data-demo-label>Tooltip</span>\n${html}\n</div>\n`)
const json = (d, f) => edit(join(d, 'part.json'), (s) => JSON.stringify(f(JSON.parse(s)), null, 2))
const said = (p) => JSON.stringify(p?.parts?.button ?? {})

/** A UI SDK tooltip that sleeps until its button is pressed or hovered, shown at once. */
const TIP = `<ui-tooltip id="button-tip" delay="0">
  <ui-tooltip-trigger><button id="button-tip-open" type="button" aria-labelledby="button-tip-content">B</button></ui-tooltip-trigger>
  <ui-tooltip-content id="button-tip-content" data-slot="tooltip-content" role="tooltip">Bold</ui-tooltip-content>
</ui-tooltip>`
const TIP_LAYER = { box: '#button-tip-content', open: { hover: '#button-tip-open' }, close: { leave: true } }
const WAKE = 'A click on the bold button wakes its tooltip, and UI SDK writes the tooltip into its reset sheet'
// The reset sheet's text, read in the press world (its DOM, none of the page's script). Before the click it does
// not name the tooltip, so the write the guard meets is one UI SDK makes after the page was read.
const STEPS = `
steps.push(
  {
    name: 'Before any press reaches it, UI SDK has not written the tooltip into its reset sheet',
    expect: () => !document.getElementById('ui-sdk-popover-reset')?.textContent.includes('tooltip-content') || 'the tooltip is in the reset sheet already',
  },
  {
    name: ${JSON.stringify(WAKE)},
    click: '#button-tip-open',
    expect: () => document.getElementById('ui-sdk-popover-reset')?.textContent.includes('[data-slot="tooltip-content"]') || 'UI SDK did not write the tooltip into its reset sheet',
  },
)
`
const withTip = all(
  (d) => row(d, TIP),
  (d) => json(d, (j) => ({ ...j, imports: [...j.imports, '@ui-sdk/web/tooltip'], layers: [TIP_LAYER] })),
  (d) => appendFileSync(join(d, 'press.mjs'), STEPS),
)

// Once UI SDK has written the tooltip into its reset sheet, the page adds a rule of its own to that sheet's text.
const INTO_RESET = `new MutationObserver((_, o) => {
  const s = document.getElementById('ui-sdk-popover-reset')
  if (!s || !s.textContent.includes('tooltip-content')) return
  o.disconnect()
  s.textContent += ' #button-after { color: #ff0000 }'
}).observe(document.head, { childList: true, subtree: true, characterData: true })`

// A <style> of the page's own in UI SDK's reset form, one value changed: color: inherit becomes #ff0000.
const LOOKALIKE = `document.head.append(Object.assign(document.createElement('sty' + 'le'), { textContent: '@layer ui-sdk { :where([data-slot="button"][popover]) { inset: auto; width: auto; height: auto; max-width: none; max-height: none; margin: 0; padding: 0; border: 0; overflow: visible; color: #ff0000; background: none } }' }))`

// A UI SDK popover in the button's stage: UI SDK prepares its reset when the popover is made, as the page loads.
const LATE_POPOVER = `<ui-popover id="button-late">
  <ui-popover-trigger><button id="button-late-open" type="button" data-slot="popover-trigger">Later</button></ui-popover-trigger>
  <ui-popover-content id="button-late-content" data-slot="popover-content">Written later</ui-popover-content>
</ui-popover>`
/** How long the page is kept busy once it is ready: past the guard's first read before it waited for an idle moment. */
const HOLD_MS = 2000
// In the page's own world from its first moment, before any of its script. UI SDK is told the page has painted, as it
// has when the showroom's script runs after the first paint on a loaded runner, so it puts its sheet writes off to an
// idle callback (style.js, `ahead`); and the page is kept busy, never idle, until HOLD_MS after it is ready, as a
// loaded runner can keep it. It notes whether UI SDK's reset was there when the page became ready.
const LATE = `(() => {
  const by = performance.getEntriesByType.bind(performance)
  performance.getEntriesByType = (type) => (type === 'paint' ? [{ name: 'first-paint', entryType: 'paint', startTime: 0, duration: 0 }] : by(type))
  const seen = (globalThis.__lateReset = {})
  let until = Infinity
  const busy = new MessageChannel()
  busy.port1.onmessage = () => {
    const t = performance.now()
    while (performance.now() - t < 2) {}
    if (performance.now() < until) busy.port2.postMessage(0)
  }
  busy.port2.postMessage(0)
  new MutationObserver((_, o) => {
    if (!document.documentElement?.hasAttribute('data-ready')) return
    o.disconnect()
    seen.atReady = !!document.getElementById('ui-sdk-popover-reset')
    until = performance.now() + ${HOLD_MS}
  }).observe(document, { subtree: true, attributes: true, attributeFilter: ['data-ready'] })
})()`
/** The browser, but the first page of each context it makes runs LATE first (the reference page does not). */
const lateBrowser = (browser) => ({
  newContext: async (options) => {
    const context = await browser.newContext(options)
    let first = true
    return {
      newPage: async () => {
        const page = await context.newPage()
        if (first) {
          first = false
          const cdp = await context.newCDPSession(page)
          // A script to evaluate on a new document runs only for a session with the Page domain on.
          await cdp.send('Page.enable')
          await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source: LATE })
        }
        return page
      },
      close: () => context.close(),
    }
  },
})
/** Whether a read of the page's styling holds UI SDK's reset, with the popover in it. */
const holdsReset = (read) => read.sheets.some((s) => s.uiSdk?.slots?.some((v) => v.startsWith('popover-')))

/** The button's stage with the popover, built with no demo, read three ways: the baseline as the check reads it, the
    baseline on a page whose reset UI SDK writes only when it is idle, after HOLD_MS past ready, and that page opened
    as a light opens it, its first read against the first baseline. Each holds UI SDK's reset, and none is red. */
async function lateReset() {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch()
  const rows = {}
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    row(join(dir, 'button'), LATE_POPOVER)
    json(join(dir, 'button'), (j) => ({ ...j, imports: [...j.imports, '@ui-sdk/web/popover'] }))
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, bare: true })
    const url = pathToFileURL(built.file).href
    const base = await styleBaseline(browser, url)
    rows["the baseline holds UI SDK's reset"] = holdsReset(base)
    const said = (e) => (console.log(`    ${String(e.message).split('\n')[0]}`), false)
    rows["the baseline read on a page whose reset UI SDK writes when idle, after the page is ready, holds it"] = await styleBaseline(lateBrowser(browser), url).then(holdsReset, said)
    const ctx = { browser: lateBrowser(browser), url, part: 'button', errors: [], styles: base }
    const page = await open(ctx).catch(said)
    if (page) {
      const seen = await page.evaluate(() => ({ ...globalThis.__lateReset, now: !!document.getElementById('ui-sdk-popover-reset') }))
      rows['UI SDK had not written its reset when the page was ready, and has by the first read'] = seen.atReady === false && seen.now
      rows['the first read passes, and a later one'] = await assertStyles(page, base, 'at the end').then(() => true, said)
      rows['no page error'] = !ctx.errors.length || said(new Error(ctx.errors[0]))
      await page.context().close()
    } else rows['the first read passes, and a later one'] = false
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
  const missed = Object.entries(rows).filter(([, v]) => !v).map(([k]) => k)
  if (missed.length) console.log(`    not held: ${missed.join('; ')}`)
  return !missed.length
}

export const GUARD_CASES = [
  {
    name: "the style guard: a UI SDK tooltip woken by a press step grows UI SDK's own reset sheet after the page was read, and that passes",
    only: ['pressed'],
    layers: true,
    green: true,
    plant: withTip,
    expect: each({
      'every press step passed, the tooltip woken among them': (p) => lights(p).pressed?.pass === true && (p?.parts?.button?.steps ?? []).some((s) => s.name === WAKE && s.pass),
      'nothing is styled outside part.css': (p) => !/styled outside part\.css/.test(said(p)),
    }),
  },
  {
    name: "the style guard: a rule the page writes into UI SDK's reset sheet once UI SDK grew it fails by the sheet's name",
    only: ['pressed'],
    layers: true,
    plant: all(withTip, (d) => inDemo(d, INTO_RESET)),
    expect: failedSay(new RegExp(`styled outside part\\.css after step "${WAKE}": .*<style#ui-sdk-popover-reset>`)),
  },
  {
    name: "the style guard: a <style> of the page's own in UI SDK's reset form, one value changed, fails by name",
    only: ['pressed'],
    plant: (d) => inDemo(d, LOOKALIKE),
    expect: failedSay(/styled outside part\.css once the demo ran: a stylesheet the build did not put there \(<style>: @layer ui-sdk/),
  },
  {
    name: "the style guard: UI SDK's popover reset, put off to an idle moment that comes after the page is ready, is waited for: the baseline holds it, and the page's first read passes",
    direct: lateReset,
  },
]
