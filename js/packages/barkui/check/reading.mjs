// One full reading of a part's stage in the view the page is in: every control's
// boundary, and every text run and graphic read from pixels (see drawn.mjs and
// boundary.mjs). All of it goes through the check's own isolated world and CDP.
import { capture, primeCapture } from './capture.mjs'
import { UNNAMED } from './layers.mjs'
import { checkPage, limit, withPageCleanup } from './limit.mjs'
import { REST_WAIT_MS } from './probes.mjs'

const DOM_TIMEOUT_MS = 5000
// The rest gate takes up to 2 s. Allow 15 s for document.fonts.ready (which has no timer of its own)
// and 3 s for the initial layout, relayout, frames and CDP.
const REFERENCE_LAYOUT_TIMEOUT_MS = REST_WAIT_MS + 15000 + 3000
// After the 2 s rest gate, allow 10 s to decode one PNG and read its pixels, plus 3 s for CDP and scheduling.
const PNG_READ_TIMEOUT_MS = REST_WAIT_MS + 10000 + 3000
// After the 2 s rest gate, allow 20 s for up to four decodes and pixel reads, plus 8 s to compare and reply.
const DRAWN_COMPARISON_TIMEOUT_MS = REST_WAIT_MS + 20000 + 8000
const fmt = (n) => n.toFixed(2)
/** What this process's readings left out because nothing in them reads it: readings made, those with a named box
    open, those that took no capture with every graphic unpainted, and those that took no capture behind the open
    boxes. The selftest's rows read it. */
export const skipped = { readings: 0, layer: 0, graphics: 0, under: 0 }
/** The fail for a reading that took no capture behind the open boxes, as nothing in them stood on what the page
    draws there, and then read a ground from it all the same: never green. */
export const UNSEEN_UNDER = (at) => `the check took no capture behind the open boxes, as nothing in them stood on it, yet ${at} reads its ground from it`
/** The fail for a control whose ground cannot be read (boundary.mjs boundaries): its boundary is not measured, and
    never passes in silence. */
export const UNREAD_CONTROL = (at) => `the ground under the control at ${at} could not be read, so its boundary cannot be measured at 3:1`

/** `waits`: this view's waits on the sheet (verdict); the reading marks each text drawn in one of their pairs. */
export async function readView(page, part, waits = []) {
  // A judged moment: first note which of the part's rules apply now (coverage.mjs).
  if (page.barkCover) await page.barkCover()
  const sel = `[data-part="${part.name}"]`
  const world = page.barkCheck
  const scale = page.barkScale
  // Every capture goes through capture.mjs: the page at rest, or red by name.
  const shoot = (clip) => capture(page, world, clip)
  // The stage's box, widened to whole CSS pixels (so whole device pixels too): a capture's pixels are the page's own.
  // With a box of the part's layers open in the top layer, the capture covers that box too, and what the page draws
  // behind it is captured first with the open boxes hidden (layers.mjs), when anything in them stands on it.
  await primeCapture(page, world, sel, 'a reading')
  // A checked page holds no shadow root of its own (no part makes one): one found, of any mode, is red by name, as
  // the check does not read inside it. The browser's own roots (an input's, a select's) are not the page's.
  if (page.barkCdp) {
    const { root } = await limit(() => page.barkCdp.send('DOM.getDocument', { depth: -1, pierce: true }), DOM_TIMEOUT_MS, 'reading shadow roots with DOM.getDocument', page)
    const hosts = []
    const walk = (n) => {
      for (const s of n.shadowRoots ?? []) if (s.shadowRootType !== 'user-agent') hosts.push(`${n.localName}${n.attributes?.includes('id') ? `#${n.attributes[n.attributes.indexOf('id') + 1]}` : ''}`)
      for (const c of [...(n.children ?? []), ...(n.shadowRoots ?? []), ...(n.contentDocument ? [n.contentDocument] : [])]) walk(c)
    }
    walk(root)
    if (hosts.length) throw new Error(`the check could not read (not a fault of the part): unread: shadow root at ${hosts.slice(0, 3).join('; ')}`)
  }
  const open = await world(([s, b]) => window.__barkCheck.layers(document.querySelector(s), b), [sel, (part.json.layers ?? []).map((l) => l.box)])
  const clip = await world(([s, boxes]) => {
    const r = document.querySelector(s).getBoundingClientRect()
    const all = [{ x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height }, ...boxes]
    const x = Math.floor(Math.min(...all.map((b) => b.x)))
    const y = Math.floor(Math.min(...all.map((b) => b.y)))
    return { x, y, w: Math.ceil(Math.max(...all.map((b) => b.x + b.w))) - x, h: Math.ceil(Math.max(...all.map((b) => b.y + b.h))) - y }
  }, [sel, open.boxes])
  checkPage(page)
  skipped.readings++
  if (open.boxes.length) skipped.layer++
  // The capture behind the open boxes is read only by a ground that stands on it (effectiveBg, probes.mjs): it is
  // taken when some element in an open box does, by the same walk, and otherwise not. A ground read from it all
  // the same is red by name (UNSEEN_UNDER).
  const behindRead = open.boxes.length > 0 && (await world(() => window.__barkCheck.seeThrough()))
  if (behindRead) {
    await withPageCleanup(page, async () => {
      await world(async (_, mark) => (window.__barkCheck.hideLayers(true), await window.__barkCheck.frame(mark)))
      const behind = await shoot(clip)
      await world(([png, c, k]) => window.__barkCheck.decodeUnder(png, c, k), [behind, clip, scale], PNG_READ_TIMEOUT_MS, 'barkui-check decoding the background PNG with')
      await world(() => window.__barkCheck.under(true))
    }, () => world(async (_, mark) => (window.__barkCheck.hideLayers(false), await window.__barkCheck.frame(mark))))
  } else if (open.boxes.length) {
    checkPage(page)
    skipped.under++
    await world(() => window.__barkCheck.skipUnder())
  }
  return withPageCleanup(page, async () => {
    const can = page.barkCensus ? await page.barkCensus(part) : []
    const read = await readNow(page, part, waits, { sel, world, scale, shoot, clip })
    const unseen = open.boxes.length && !behindRead ? await world(() => window.__barkCheck.unseenUnder()) : []
    return { ...read, unnamed: open.unnamed, can, unseen }
  }, () => open.boxes.length && world(() => window.__barkCheck.under(null)))
}

async function readNow(page, part, waits, { sel, world, scale, shoot, clip }) {
  const bounds = await world(([s, t]) => window.__barkCheck.boundaries(document.querySelector(s), t), [sel, part.json.textOnly ?? []])
  // The things of the view and, for any not yet drawn alone, their references, drawn and measured in the
  // reference tab (see drawn.mjs) so the page under test is never laid out differently.
  const { missing, graphics, marks } = await world((s) => window.__barkCheck.things(document.querySelector(s)), sel)
  if (missing.length) {
    const specs = await world((keys) => window.__barkCheck.specs(keys), missing)
    const ref = page.barkRef
    const at = await ref.world(async (list, mark) => {
      const at = await window.__barkCheck.alone(list, mark)
      await window.__barkCheck.frame(mark)
      return at
    }, specs, REFERENCE_LAYOUT_TIMEOUT_MS, 'barkui-ref laying out reference fonts with')
    const png = await capture(ref.page, ref.world, at)
    const alone = await ref.world(([p, c, k]) => window.__barkCheck.measureAlone(p, c, k), [png, at, scale], PNG_READ_TIMEOUT_MS, 'barkui-ref measuring the reference PNG with')
    await world((list) => window.__barkCheck.keep(list), alone)
  }
  // A caret blinks, so it could be in one capture and not another by chance: every capture is taken without it.
  // A selection is painted in the browser's colours, not the field's: every capture is taken with it painted plain.
  let drawn
  const without = {}
  await withPageCleanup(page, async () => {
    // Each change of the checker's and the frame after it go to the page in one call, in the order they always ran.
    await world(async (_, mark) => {
      window.__barkCheck.caret(false)
      window.__barkCheck.selection(false)
      await window.__barkCheck.frame(mark)
    })
    drawn = await shoot(clip)
    // Only take a capture with graphics or marks unpainted when the reading uses it (judge, drawn.mjs).
    checkPage(page)
    if (!graphics) skipped.graphics++
    const captures = ['glyphs']
    if (graphics) captures.push('graphics')
    if (marks) captures.push('marks')
    for (const what of captures) {
      await world(async (w, mark) => (window.__barkCheck.unpaint(w), await window.__barkCheck.frame(mark)), what)
      without[what] = await shoot(clip)
    }
  }, () => world(async (_, mark) => {
      window.__barkCheck.unpaint(null)
      window.__barkCheck.caret(true)
      window.__barkCheck.selection(true)
      await window.__barkCheck.frame(mark)
  }))
  const pairs = waits.map((w) => [w.text, w.ground])
  const seen = await world(([a, b, c, m, cl, k, s, p]) => window.__barkCheck.judge(a, b, c, m, cl, k, document.querySelector(s), p),
    [drawn, without.glyphs, without.graphics ?? null, without.marks ?? null, clip, scale, sel, pairs], DRAWN_COMPARISON_TIMEOUT_MS, 'barkui-check comparing drawn pixels with')
  return { ...seen, bounds }
}

/** The least a label's picture may match its reference (match.mjs). An honest label reads 1.00 on macOS and
    Linux; the selftest's ladder pins what a step below this costs (docs/PARTS.md "What the check proves"). */
export const MATCH_MIN = 0.975
const NEEDS = { text: 4.5, graphic: 3 }

/** What a reading fails on, text first; the weakest text, graphic and label that draw; the least share of itself
    that a graphic draws. Disabled things must draw in full but are not held to contrast. A drawn text under 4.5:1
    is let through only by a wait on the sheet (`waits`, those of this view, see build/sheet-waits.mjs) whose two
    tokens it is drawn in, and only while it measures no worse than the wait records; `waited` says which. */
export function verdict(view, where = '', waits = []) {
  const fails = []
  const waited = []
  const weakest = { text: { ratio: Infinity, at: '' }, graphic: { ratio: Infinity, at: '' }, share: 1, label: { match: Infinity, at: '' } }
  for (const kind of ['text', 'graphic']) {
    for (const t of view.things.filter((x) => x.kind === kind)) {
      const label = t.match !== undefined
      if (t.draws && label && t.match < weakest.label.match) weakest.label = { match: t.match, at: t.at }
      if (t.draws && !label && t.share !== null) weakest.share = Math.min(weakest.share, t.share)
      if (!t.draws) fails.push(`${where}${t.mark ? 'mark' : kind} does not draw at ${t.at}`)
      else if (label && t.match < MATCH_MIN) fails.push(`${where}label is not drawn as itself: ${fmt(t.match)} of it matches its own words drawn alone, needs ${MATCH_MIN}, at ${t.at}`)
      else if (!label && t.share !== null && t.share < 0.9) fails.push(`${where}${kind === 'text' ? 'label' : 'graphic'} is cut: ${Math.round(t.share * 100)}% of it draws at ${t.at}`)
      else if (!t.quiet) {
        const w = kind === 'text' && t.ratio < NEEDS.text && t.fits !== undefined ? waits[t.fits] : null
        if (w && +fmt(t.ratio) >= w.measured) {
          waited.push({ wait: w, ratio: t.ratio, at: t.at })
          continue
        }
        if (t.ratio < weakest[kind].ratio) weakest[kind] = { ratio: t.ratio, at: t.at }
        if (w) fails.push(`${where}drawn text ${fmt(t.ratio)}:1 at ${t.at}, under the ${w.measured}:1 its wait on the sheet records`)
        else if (t.ratio < NEEDS[kind]) {
          if (t.mark) fails.push(`${where}drawn mark ${fmt(t.ratio)}:1 against its fill at ${t.at}, needs ${NEEDS.graphic}:1`)
          else fails.push(`${where}drawn ${kind} ${fmt(t.ratio)}:1 at ${t.at}`)
        }
      }
    }
  }
  for (const at of view.unnamed ?? []) fails.push(`${where}${UNNAMED(at)}`)
  for (const at of view.unseen ?? []) fails.push(`${where}${UNSEEN_UNDER(at)}`)
  for (const f of view.can ?? []) fails.push(`${where}${f}`)
  for (const at of view.grown ?? []) fails.push(`${where}a reader put a child into ${at}, an element it measures`)
  for (const at of view.empty) fails.push(`${where}control has nothing to show at ${at}`)
  for (const at of view.unlabelled) fails.push(`${where}text-only ${at} has no text label`)
  for (const at of view.bounds.unread ?? []) fails.push(`${where}${UNREAD_CONTROL(at)}`)
  for (const m of view.bounds.misnamed) if (m.ratio < 3) fails.push(`${where}text-only ${m.at} draws its ${m.by} at ${fmt(m.ratio)}:1; drop it or meet 3:1`)
  // Highlighted rows (boundary.mjs): a bar drawn on the row, a quiet fill under one step.
  for (const f of view.bounds.highlight?.fails ?? []) fails.push(`${where}${f}`)
  return { fails, weakest, waited }
}
