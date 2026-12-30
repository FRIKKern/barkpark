// The selftest's cases for UI SDK's own sheets (check/guard.mjs UI_SDK_SHEETS): a UI SDK tooltip woken by a press
// step after the page was read grows UI SDK's reset sheet, and that passes; a rule the page writes into that sheet,
// or a sheet of the page's own in UI SDK's form with one value changed, fails by the sheet's name; a reset UI SDK
// puts off to an idle moment that comes after the page is ready is waited for by the page's first read, but a read
// with any other finding fails at once, and a reset the page removes is still gone after the wait.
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
  (d) => json(d, (j) => ({ ...j, imports: [...j.imports, 'tooltip'], layers: [TIP_LAYER] })),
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
// loaded runner can keep it. It notes whether UI SDK's reset was there when the page became ready. With `rogue`, the
// page also holds a <style> of its own from ready until it is idle again: a finding the first read makes beside the
// missing reset, gone by the time an idle moment comes.
const late = (rogue) => `(() => {
  const by = performance.getEntriesByType.bind(performance)
  performance.getEntriesByType = (type) => (type === 'paint' ? [{ name: 'first-paint', entryType: 'paint', startTime: 0, duration: 0 }] : by(type))
  const seen = (globalThis.__lateReset = {})
  let until = Infinity
  const busy = new MessageChannel()
  busy.port1.onmessage = () => {
    const t = performance.now()
    while (performance.now() - t < 2) {}
    if (performance.now() < until) busy.port2.postMessage(0)
    else document.getElementById('button-rogue')?.remove()
  }
  busy.port2.postMessage(0)
  new MutationObserver((_, o) => {
    if (!document.documentElement?.hasAttribute('data-ready')) return
    o.disconnect()
    seen.atReady = !!document.getElementById('ui-sdk-popover-reset')
    if (${rogue}) document.head.append(Object.assign(document.createElement('style'), { id: 'button-rogue', textContent: '#button-after { color: #ff0000 }' }))
    until = performance.now() + ${HOLD_MS}
  }).observe(document, { subtree: true, attributes: true, attributeFilter: ['data-ready'] })
})()`
/** The browser, but the first page of the context it makes runs `source` first (the reference page does not). */
const lateBrowser = (browser, source) => ({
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
          await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source })
        }
        return page
      },
      close: () => context.close(),
    }
  },
})
/** Whether a read of the page's styling holds UI SDK's reset, with the popover in it. */
const holdsReset = (read) => read.sheets.some((s) => s.uiSdk?.slots?.some((v) => v.startsWith('popover-')))

/** The button's stage with the popover, built with no demo: its baseline, as the check reads it, holds UI SDK's reset;
    the same page, whose reset UI SDK writes only when it is idle, HOLD_MS past ready, is opened as a light opens it.
    `rows` gets the baseline and that page's first read, the page (or what open threw), and says what held. */
async function lateReset(rogue, rows) {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch()
  const told = (e) => (console.log(`    ${String(e.message).split('\n')[0]}`), false)
  const out = {}
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    row(join(dir, 'button'), LATE_POPOVER)
    json(join(dir, 'button'), (j) => ({ ...j, imports: [...j.imports, 'popover'] }))
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, bare: true })
    const url = pathToFileURL(built.file).href
    const base = await styleBaseline(browser, url)
    out["the baseline holds UI SDK's reset"] = holdsReset(base)
    const ctx = { browser: lateBrowser(browser, late(rogue)), url, part: 'button', errors: [], styles: base }
    const page = await open(ctx).catch((e) => ((out.threw = String(e.message).split('\n')[0]), null))
    Object.assign(out, await rows({ page, base, ctx, threw: out.threw, told }))
    if (page) await page.context().close()
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
  const missed = Object.entries(out).filter(([k, v]) => k !== 'threw' && !v).map(([k]) => k)
  if (missed.length) console.log(`    not held: ${missed.join('; ')}${out.threw ? `; open threw: ${out.threw}` : ''}`)
  return !missed.length
}
// The demo cannot see the binding, fake a mark or intercept the isolated world's marks.
async function privateTiming(page) {
  const hidden = await page.evaluate(() => {
    const visible = '__barkTiming' in window
    Object.defineProperty(window, '__barkTiming', { value: () => { throw new Error('intercepted') } })
    return !visible
  })
  const ordinary = await page.barkCheck((n) => n + 1, 41)
  const thrown = await page.barkCheck(() => { throw new Error('page error') }).catch((e) => e.message)
  const late = await page.barkCheck(function stuck() { return new Promise(() => {}) }, null, 1000).catch((e) => e.message)
  return hidden && ordinary === 42 && thrown === 'Error: page error' &&
    /timed out after 1s: button .*stuck .*guard-cases\.mjs:\d+:\d+ .*total=\d+ms .*waiting for initial rest → function=\d+ms, since last signal=[1-9]\d*ms \(finish missing\)$/.test(late)
}

// The page passes its reads once UI SDK has written its reset late.
const latePasses = async ({ page, base, ctx, threw, told }) => {
  if (!page) return { 'the first read passes, and a later one': told(new Error(threw)) }
  const seen = await page.evaluate(() => ({ ...globalThis.__lateReset, now: !!document.getElementById('ui-sdk-popover-reset') }))
  return {
    'UI SDK had not written its reset when the page was ready, and has by the first read': seen.atReady === false && seen.now,
    'the first read passes, and a later one': await assertStyles(page, base, 'at the end').then(() => true, told),
    'the page cannot fake or intercept the timing, values and errors survive': await privateTiming(page),
    'no page error': !ctx.errors.length || told(new Error(ctx.errors[0])),
  }
}
// The first read finds the reset missing and a <style> of the page's own: red at once, by that sheet's name, though
// both would read as the build's by the time an idle moment came.
const ROGUE = /^styled outside part\.css once the demo ran: a stylesheet the build did not put there \(<style#button-rogue>: #button-after/
const rogueRed = async ({ page, threw }) => ({ "the first read fails by the page's own sheet, at once": !page && ROGUE.test(threw ?? '') })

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
    name: "the style guard: UI SDK's popover reset, put off to an idle moment that comes after the page is ready, is waited for, and the page's first read passes",
    direct: () => lateReset(false, latePasses),
  },
  {
    name: "the style guard: a <style> of the page's own beside UI SDK's reset not yet written fails at once by its name, and is not waited past",
    direct: () => lateReset(true, rogueRed),
  },
  {
    name: "the style guard: a UI SDK reset the page removes is still gone once the guard has waited for an idle moment, and fails by name",
    only: ['pressed'],
    plant: all(
      (d) => row(d, LATE_POPOVER),
      (d) => json(d, (j) => ({ ...j, imports: [...j.imports, 'popover'] })),
      (d) => inDemo(d, "document.getElementById('ui-sdk-popover-reset').remove()"),
    ),
    expect: failedSay(/styled outside part\.css once the demo ran: a stylesheet the build put there is gone \(<style#ui-sdk-popover-reset>\)/),
  },
]
