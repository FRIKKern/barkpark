// The run-time half of "only part.css and the base styles style the stage".
// The demo lint names a styling line; this guard catches whatever dodges it.
// It reads the page from an isolated world over CDP, so page script (a demo, a
// press step) can neither see nor patch what it reads. It compares the page
// with the same build run without any demo (the baseline): the stylesheets,
// their rules, adopted sheets, and animations started from script. For style
// attributes it asks the census's world for placement's fails each time it
// looks (placement.mjs; docs/PARTS.md "Placement" says what is read and when).
import { limit } from './limit.mjs'
import { REST_WAIT_MS, source } from './probes.mjs'

// UI SDK's own sheets (writeStyle in foundation/platform/style.js): it writes them when a
// popup is prepared or first wakes, which may come after the baseline was read, and grows its reset as more popups
// wake. They are known by their text alone, never by an id a page could also give: a <style> whose rules read back
// exactly as UI SDK's hidden sheet (enforceHidden), or as its popover reset (resetPopoverStyles in
// foundation/popups/popup.js) over a list of `[data-slot="…"]` selectors, each with [popover]. Any other rule in
// such a sheet, a reset that lost a selector the baseline had, or a rule in any other sheet is a change, as before.
export const UI_SDK_SHEETS = {
  hidden: '@layer ui-sdk { :where([data-slot][hidden]:not([hidden="until-found"])) { display: none !important } }',
  reset: [
    '@layer ui-sdk { :where(',
    ') { inset: auto; width: auto; height: auto; max-width: none; max-height: none; margin: 0; padding: 0; border: 0; overflow: visible; color: inherit; background: none } }',
  ],
}

// UI SDK writes a sheet at once only while the page has not yet painted. Once it has, a popup prepared then (the
// showroom's script can run after the first paint on a loaded runner) has its reset and hidden sheet written in an
// idle callback with no time limit (`ahead` in foundation/platform/style.js), which may come after the page is ready
// and at rest. So when a read's one finding is a UI SDK sheet of the baseline's missing, the guard waits for an idle
// callback of its own, asked for after UI SDK's, and reads again; any other finding is red at once. Idle callbacks
// run in the order they were asked for, and the page's worlds share the one list, so by then every write UI SDK put
// off before the first read has been made: a sheet still missing is gone, as before. No sheet is let through for it.
// Only that read waits: a page with many others in its renderer can go long without an idle moment, and UI SDK's
// own write waits for the same moment.
export const IDLE_MS = 10000
export const NOT_IDLE = `the page was not idle once in ${IDLE_MS / 1000} s, when UI SDK would write its own sheets`

// Runs in the isolated world: the page's styling, read at once (ms 0) or once the page has been idle (null when it
// has not been within ms). Rule text is read wherever the world may read it; a linked sheet it may not read counts by
// its file name. A <style> is named by its id, if it has one, so a fail says which sheet changed.
async function snapshot([own, ms], mark) {
  if (ms) {
    mark?.('waiting for idle')
    const idle = await new Promise((done) => {
      const late = setTimeout(() => done(false), ms)
      requestIdleCallback(() => {
        clearTimeout(late)
        done(true)
      })
    })
    mark?.('function')
    if (!idle) return null
  }
  const rules = (s) => { try { return [...s.cssRules].map((r) => r.cssText).join('\n') } catch { return null } }
  const tag = (e) => e.localName + (e.id ? '#' + e.id : '')
  // Text as this browser reads it back, from a sheet of the isolated world's own.
  const read = (css) => { const s = new CSSStyleSheet(); s.replaceSync(css); return rules(s) }
  const hidden = read(own.hidden)
  const ownSheet = (s, text) => {
    if (!s.ownerNode || s.ownerNode.localName !== 'style' || text === null) return null
    if (text === hidden) return { hidden: true }
    const slots = [...text.matchAll(/\[data-slot="((?:[^"\\]|\\.)*)"\]\[popover\]/g)].map((m) => m[1])
    if (!slots.length) return null
    const reset = own.reset[0] + slots.map((v) => `[data-slot="${v}"][popover]`).join(', ') + own.reset[1]
    return text === read(reset) ? { slots } : null
  }
  const sheets = [...document.styleSheets].map((s) => {
    const text = rules(s)
    return { name: s.href ? s.href.split('/').pop() : '<' + (s.ownerNode ? tag(s.ownerNode) : 'constructed') + '>', rules: text, uiSdk: ownSheet(s, text) }
  })
  const roots = [document, ...[...document.querySelectorAll('*')].map((e) => e.shadowRoot).filter(Boolean)]
  const adopted = roots.flatMap((r) => [...r.adoptedStyleSheets].map(rules))
  const animated = document.getAnimations().filter((a) => !(a instanceof CSSTransition || a instanceof CSSAnimation)).map((a) => (a.effect && a.effect.target ? tag(a.effect.target) : 'the page'))
  return { sheets, adopted, animated }
}

// Each evaluation gets up to 2 s for the initial rest gate, then 4 s for the read, its frames and CDP overhead.
const WORLD_TIMEOUT_MS = REST_WAIT_MS + 4000
// settle() can wait another 2 s for rest and 2 s for colours. Leave 2 s for its frames and CDP.
const SETTLE_TIMEOUT_MS = 2 * REST_WAIT_MS + 2000 + 2000

export const settlePage = (page) => page.barkCheck((_, mark) => window.__barkCheck.settle(mark), null, SETTLE_TIMEOUT_MS, 'settling the page')

/** Runs functions in an isolated world of the page's main frame: it shares the DOM with the page but
    none of its script, so nothing the page (a demo) does to its globals or prototypes reaches it.
    `fn` is serialised; it gets one JSON argument and may return a promise. A second parameter opts into wait signals. */
export async function isolate(page, name, at = {}) {
  const cdp = await limit(() => page.context().newCDPSession(page), WORLD_TIMEOUT_MS, `opening the ${name} CDP session`, page)
  const ask = (method, params, ms = WORLD_TIMEOUT_MS, what = name, detail) => limit(() => cdp.send(method, params), ms, `${what} ${method}`, page, detail)
  const { frameTree } = await ask('Page.getFrameTree')
  const { executionContextId } = await ask('Page.createIsolatedWorld', { frameId: frameTree.frame.id, worldName: name, grantUniveralAccess: true })
  // Send in session order, without waiting for optional diagnostics to succeed.
  const pending = new Map()
  let next = 0, spare
  const now = () => { try { return performance.now() } catch { return NaN } }
  try {
    cdp.on('Runtime.bindingCalled', ({ name, executionContextId: id, payload }) => {
      if (id !== executionContextId || name !== '__barkTiming') return
      const [key, index, phase] = payload.split(':')
      pending.get(key)?.(Number(index), phase)
    })
    void cdp.send('Runtime.addBinding', { name: '__barkTiming', executionContextId }).catch(() => {})
  } catch { /* Reading the page does not depend on a timing binding. */ }
  return async (fn, arg = null, ms = WORLD_TIMEOUT_MS, what = name, target = null) => {
    // Reuse the expression only after every signal arrived, so V8 can cache repeated reads.
    const key = spare ?? String(++next)
    spare = undefined
    const origin = new Error()
    const code = source(fn)
    const { part, skin, scheme, surface, partPages } = at
    if (target) for (const field of Object.keys(target)) at[field] = undefined
    const expression = `(async () => {
      let index = 0
      const mark = phase => { try { if (index >= 0) globalThis.__barkTiming('${key}:' + index++ + ':' + phase) } catch {} }
      mark('waiting for initial rest')
      await globalThis.__barkCheck?.toRest?.()
      mark('function')
      try { return await (${code})(${JSON.stringify(arg)}${fn.length === 2 ? ', mark' : ''}) } finally { mark('finish'); index = -1 }
    })()`
    const sent = now()
    const elapsed = () => Math.round(now() - sent)
    const signals = []
    pending.set(key, (index, phase) => signals.push(index === signals.length ? { phase, ms: elapsed() } : null))
    // Only Node's clock. These are intervals between received signals, including transport.
    const timeline = (total) => {
      const site = origin.stack?.split('\n')[2]?.match(/[^/\\ ()]+\.mjs:\d+:\d+/)?.[0]
      const label = fn.name || code.match(/__barkCheck\.(\w+)/)?.[1] || 'anonymous'
      const call = [part, skin, scheme, surface, target && 'to ' + Object.values(target).join(' '), label, site].filter(Boolean).join(' ')
      if (!Number.isFinite(total) || total < 0) return call + ' timing missing'
      const line = `${call} total=${total}ms (includes waits, frames and timers)`
      let last = 'sent', time = 0
      const gaps = []
      for (const signal of signals) {
        if (!signal || !Number.isFinite(signal.ms) || signal.ms < time || signal.ms > total) return line + ' signal times missing'
        gaps.push(`${last} → ${signal.phase}=${signal.ms - time}ms`)
        last = signal.phase
        time = signal.ms
      }
      if (!gaps.length) return line + ' waiting for first signal, page times missing'
      gaps.push(`${last === 'finish' ? 'reply' : 'since last signal'}=${total - time}ms`)
      return line + ' Node gaps: ' + gaps.join(', ') + (last === 'finish' ? '' : ' (finish missing)')
    }
    const describe = (total = elapsed()) => {
      try { return timeline(total) } catch { return 'timing missing' }
    }
    try {
      const { result, exceptionDetails } = await ask('Runtime.evaluate', { expression, contextId: executionContextId, returnByValue: true, awaitPromise: true }, ms, what, describe)
      if (exceptionDetails) throw new Error(String(exceptionDetails.exception?.description ?? exceptionDetails.text).split('\n')[0])
      if (target) Object.assign(at, target)
      return result.value
    } finally {
      pending.delete(key)
      if (signals.at(-1)?.phase === 'finish' && signals.every(Boolean)) spare = key
      const duration = elapsed()
      if (partPages && (!partPages.longest || duration > partPages.longest.elapsed)) partPages.longest = { elapsed: Number.isFinite(duration) ? duration : -1, line: `${what} ${describe(duration)}` }
    }
  }
}

/** A reader of the page's styling, in an isolated world of its own: at once, or with `idle` once the page has been
    idle (null when it has not been within IDLE_MS). */
export async function styleReader(page, at) {
  const run = await isolate(page, 'barkui-guard', at)
  return (idle = false) => {
    const wait = idle ? IDLE_MS : 0
    // The idle retry adds its full 10 s wait to the ordinary evaluation budget.
    return run(snapshot, [UI_SDK_SHEETS, wait], wait + WORLD_TIMEOUT_MS)
  }
}

/** Whether a UI SDK sheet the baseline holds is missing from the page: one UI SDK may not have written yet. */
export const uiSdkMissing = (base, now) => base.sheets.some((b) => b.uiSdk && !now.sheets.some((s) => s.name === b.name))
/** The baseline less the UI SDK sheets missing from the page: what else the page is held to while UI SDK may still
    write those. */
const lessMissing = (base, now) => ({ ...base, sheets: base.sheets.filter((b) => !(b.uiSdk && !now.sheets.some((s) => s.name === b.name))) })

/** Whether a sheet left over after the pairing is UI SDK's own write since the baseline: its hidden sheet, or its
    reset holding every selector of a reset the baseline had (which it then stands for) or of none. */
function uiSdkWrote(sh, left) {
  if (!sh.uiSdk) return false
  if (sh.uiSdk.hidden) return true
  const i = left.findIndex((b) => b.uiSdk?.slots && b.uiSdk.slots.every((v) => sh.uiSdk.slots.includes(v)))
  if (i >= 0) {
    left.splice(i, 1)
    return true
  }
  return !left.some((b) => b.uiSdk?.slots)
}

/** What changed between the baseline and now, in plain words, or null. */
export function styleChange(base, now) {
  if (now.animated.length) return `a script animation runs on ${now.animated[0]}`
  // Pair off identical sheets first; whatever is left over changed, arrived or went.
  const left = [...base.sheets]
  const extra = []
  for (const sh of now.sheets) {
    const i = left.findIndex((b) => b.name === sh.name && b.rules === sh.rules)
    if (i >= 0) left.splice(i, 1)
    else extra.push(sh)
  }
  for (const sh of extra) {
    if (uiSdkWrote(sh, left)) continue
    if (left.some((b) => b.name === sh.name)) return `the rules changed in ${sh.name.startsWith('<') ? `a ${sh.name} sheet` : sh.name}`
    return `a stylesheet the build did not put there (${sh.name}${sh.rules ? `: ${sh.rules.slice(0, 60)}` : ''})`
  }
  if (left.length) return `a stylesheet the build put there is gone (${left[0].name})`
  if (now.adopted.length !== base.adopted.length || now.adopted.some((r, i) => r !== base.adopted[i]))
    return `an adopted stylesheet the build did not put there${now.adopted[0] ? ` (${now.adopted[0].slice(0, 60)})` : ''}`
  return null
}

/** Throws, naming what changed, when the page's styling differs from the baseline, or a style attribute in the
    stage has held more than placement, or a stage stands where it may not (each placement fail too, in one line). */
export async function assertStyles(page, base, when) {
  const placed = page.barkPlacement ? await page.barkPlacement() : []
  // The placement fails first: a sheet's rule text may run over lines.
  const first = await page.barkStyles()
  let said = styleChange(base, first)
  let late = null
  // The guard waits only when a UI SDK sheet missing is the first read's one finding; any other finding is red at
  // once, from that read, so nothing it saw can be gone by a later one.
  if (said && !placed.length && uiSdkMissing(base, first) && !styleChange(lessMissing(base, first), first)) {
    const idle = await page.barkStyles(true)
    if (idle) said = styleChange(base, idle)
    else late = NOT_IDLE
  }
  const change = [...placed, said, said && late].filter(Boolean).join('; ')
  if (change) throw new Error(`styled outside part.css ${when}: ${change}`)
}
