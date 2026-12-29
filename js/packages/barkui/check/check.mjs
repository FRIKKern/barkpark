// runCheck: builds the showroom from a parts folder, drives it in headless
// Chromium with real input events, writes proof.json, and rebuilds the page so
// its lights show this run. A part whose run failed in any way (a step, a
// light, a page error, a time limit) gets no light on, and says why.
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom, outDir, proofPath, root, skinNames, tokensPath, uiSdkVersion } from '../build/showroom.mjs'
import { AT_ONCE, capacitySentence, PER_JOB } from './capacity.mjs'
import { unread } from './coverage.mjs'
import { readPartCss, sameAsShipped } from './cssom.mjs'
import { checkFrame } from './frame.mjs'
import { PartCleanupError, partPages } from './limit.mjs'
import { assertFormNames, noscript, phone, pressed, skinsAndSchemes, styleBaseline, surfacesOf } from './proofs.mjs'
import { waitLine } from '../build/sheet-waits.mjs'
import { VIEW_PAGES } from './view-pages.mjs'
import { launch, refusals } from './acts.mjs'
import { startOrder } from './jobs.mjs'
import { writePartPage } from './part-page.mjs'
import { stageOverlap } from './stage-overlap.mjs'
import { nearLine, timeLine } from './part-time.mjs'
import { LIGHTS } from './lights.mjs'

// A part's limit: 360 s, the same whatever number of parts run at the same time (AT_ONCE in capacity.mjs). It stood
// at 120 s for each of 3 parts that shared the machine; with fewer at once each part has the machine more to itself,
// and the limit stays where it stood. A hang is caught sooner, by the deadlines on individual browser calls.
export const PART_MS = 360000
export const LIGHT_NAMES = LIGHTS.map(([key]) => key)

/** Every --ui-* / --bark-* name the sheet and the base styles define. */
function variableNames() {
  const text = readFileSync(tokensPath, 'utf8') + readFileSync(join(root, 'css', 'base.css'), 'utf8')
  return [...new Set([...text.matchAll(/(--(?:ui|bark)-[\w-]+)\s*:/g)].map((m) => m[1]))]
}

// `surfaces: false` skips measuring the four unproved surfaces (a list of them measures base and those),
// `motion: false` skips the reading with motion allowed. `states: false` skips reading real states against their
// pins. The selftest can also scope the state drive to a list of selectors or to { state, rows, cover? }, a state
// and the selectors of its named rows (states.mjs). An explicit cover overrides the row selectors for the drive.
// A scoped run reads wide views in the drive's skin alone (proofs.mjs).
// `plantCss` is the selftest's planted sheet (see buildShowroom). `names` selects which parts a CI job presses
// and reads (check/jobs.mjs). Every reading uses the full showroom with only that part and its follower drawn
// (check/part-page.mjs). The other stages still connect, with every SDK module and demo running in showroom order.
// The full page, every stage drawn, is used to check for paint from the hidden stages (check/stage-overlap.mjs)
// when both wide and phone views are read. A selftest with fewer lights can request that with `checkOverlap: true`.
export async function runCheck({ dir = partsDir, out = outDir, proofFile = proofPath, only = LIGHT_NAMES, checkOverlap = false, log = console.log, surfaces = true, motion = true, states = true, plantCss = '', names = null, viewPages = VIEW_PAGES } = {}) {
  if (!checkFrame(readFileSync(tokensPath, 'utf8'), log)) return { ok: false, proof: null }

  // A refusal by the wall anywhere in this run (check/acts.mjs), a timer's or a listener's too, is an error of the run.
  const before = refusals().length
  let built
  let bare
  try {
    built = await buildShowroom({ dir, out: names ? `${out}-whole` : out, proof: proofFile, quiet: true, plantCss })
    bare = await buildShowroom({ dir, out: `${out}-bare`, proof: proofFile, quiet: true, plantCss, bare: true })
  } catch (e) {
    log(`check: ${e.message}`)
    return { ok: false, proof: null }
  }
  const unknown = (names ?? []).filter((n) => !built.parts.some((p) => p.name === n))
  if (unknown.length) {
    log(`check: no part folder named ${unknown.join(', ')}`)
    return { ok: false, proof: null }
  }
  const mine = names ? built.parts.filter((p) => names.includes(p.name)) : built.parts
  if (mine.length > PER_JOB) {
    log(`check: ${mine.length} parts in one job, more than one CI job holds. ${capacitySentence()} Split them across more jobs (check/jobs.mjs does), or read a job on CI's runner and put the reading in check/capacity.mjs.`)
    return { ok: false, proof: null }
  }
  const skins = skinNames(readFileSync(tokensPath, 'utf8'))
  // Grayscale text everywhere: with LCD text on, a layer the compositor makes non-opaque (a blend mode, say)
  // draws its glyphs another way than the reference does, and an honest label reads as cut.
  const browser = await launch({ args: ['--disable-lcd-text'] })
  // part.css as the browser parses it meets the same walls as its text, and the page's barkui.css holds each
  // part exactly as it was read alone (check/cssom.mjs).
  const judged = []
  for (const part of built.parts) {
    const { found, rules, entries } = await readPartCss(browser, part.css)
    judged.push({ name: part.name, rules, entries })
    if (!found.length) continue
    await browser.close()
    for (const f of found) log(`check: parts/${part.name}/part.css, as the browser reads it: ${f}`)
    return { ok: false, proof: null }
  }
  const sheet = join(dirname(built.file), 'barkui.css')
  const shipped = await sameAsShipped(browser, sheet, judged)
  if (shipped.length) {
    await browser.close()
    for (const f of shipped) log(`check: ${f}`)
    return { ok: false, proof: null }
  }
  // Each part is read on its own copy of the page, the stages of the other parts hidden but the one that follows it
  // (check/part-page.mjs), and its baseline is the same copy of the page built without any demo.
  const order = built.parts.map((p) => p.name)
  const written = []
  const pages = {}
  const styles = {}
  const runs = {}
  const drop = () => written.forEach((f) => rmSync(f, { force: true }))
  try {
    await assertFormNames(browser, pathToFileURL(built.file).href)
    for (const part of mine) {
      pages[part.name] = writePartPage(built.file, order, part.name)
      written.push(pages[part.name])
      const base = writePartPage(bare.file, order, part.name)
      written.push(base)
      const at = { part: part.name, skin: skins[0], scheme: 'light', surface: 'base', partPages: partPages() }
      runs[part.name] = at
      styles[part.name] = await styleBaseline(browser, pathToFileURL(base).href, at)
    }
  } catch (e) {
    await browser.close()
    drop()
    log(`check: reading the showroom: ${e.message}`)
    return { ok: false, proof: null }
  }
  const proof = { ranAt: new Date().toISOString(), browser: `Chromium ${browser.version()}`, uiSdk: uiSdkVersion, foundation: built.foundation, parts: {}, errors: [] }
  const stateScope = Array.isArray(states) ? { cover: states } : states && typeof states === 'object' ? states : null
  // Parts run AT_ONCE at a time, each in its own pages of the one browser, lightest first (check/jobs.mjs startOrder),
  // so a job's heaviest part starts last, as the others end; each part's lines print together when it ends, and
  // proof.json keeps the parts in folder order.
  const wide = only.includes('skins') || only.includes('schemes')
  let cleanupFailed = false
  const checkPart = async (part) => {
    const lines = []
    const ctx = { browser, url: pathToFileURL(pages[part.name]).href, part: part.name, face: part.json.react ? 'react' : null, errors: [], log, colourNames: variableNames(), styles: styles[part.name], surfaces, motion, states, stateScope, entries: judged.find((j) => j.name === part.name).entries, judged: new Set(), pairs: [] }
    Object.assign(ctx, runs[part.name])
    lines.push(part.name)
    const finishedLights = {}
    let measures = {}
    let paintFree = []
    let textOnly = []
    let steps = []
    let undrivenRows = []
    let viewsLine = null
    let overlap = null
    let cleanupError
    const began = performance.now()
    try {
      await ctx.partPages.run(async () => {
        if (only.includes('pressed')) ({ light: finishedLights.pressed, steps } = await pressed(ctx, part, skins))
        if (wide) {
          const looks = await skinsAndSchemes(ctx, part, skins, viewPages)
          viewsLine = looks.views
          Object.assign(finishedLights, { skins: looks.skins, schemes: looks.schemes })
          measures = looks.measures
          paintFree = looks.paintFree
          textOnly = looks.textOnly
          undrivenRows = looks.undrivenRows
        }
        if (only.includes('phone')) finishedLights.phone = await phone(ctx, part, skins, viewPages)
        if (only.includes('noscript')) finishedLights.noscript = await noscript(ctx, part)
        if (checkOverlap || (wide && only.includes('phone'))) {
          overlap = await stageOverlap({ browser, ...runs[part.name], url: pathToFileURL(built.file).href, errors: ctx.errors }, order, skins)
        }
      }, PART_MS, `part ${part.name}`)
    } catch (e) {
      if (e instanceof PartCleanupError) {
        cleanupFailed = true
        cleanupError = e.message
        ctx.errors.push(cleanupError)
      } else if (!ctx.partPages.error) ctx.errors.push(String(e.message).split('\n')[0])
    }
    const deadline = ctx.partPages.error?.message
    if (deadline) ctx.errors.unshift(deadline)
    // A timed-out proof can still finish unwinding after the contexts close.
    const lights = { ...finishedLights }
    const ms = performance.now() - began
    for (const k of LIGHT_NAMES) if (!lights[k]) lights[k] = { pass: false, detail: only.includes(k) ? 'did not finish' : 'not run in this run' }
    // Paint from another stage first among the reasons: no light reads it, and it is why the part is red.
    const offs = [...(overlap ? [overlap] : []), ...only.filter((k) => !lights[k].pass).map((k) => `${k}: ${lights[k].detail}`)]
    if (overlap) lines.push(`  ${overlap}`)
    // Coverage, once every light has read: a rule or a driven pair no judged reading saw fails the part.
    const missed = LIGHT_NAMES.every((k) => only.includes(k)) && states && !stateScope && !ctx.errors.length ? unread(ctx) : []
    for (const m of missed) lines.push(`  ${m}`)
    // Report unconfirmed cleanup first, then the first deadline and the reasons from the part's readings.
    const failed = cleanupError ?? deadline ?? undrivenRows[0] ?? ctx.errors[0] ?? offs[0] ?? missed[0]
    for (const [k, l] of Object.entries(lights)) lines.push(`  ${l.pass && !failed ? 'on ' : 'OFF'} ${k}: ${l.detail}`)
    if (viewsLine) lines.push(`  ${viewsLine}`)
    if (lights.phone?.views) lines.push(`  ${lights.phone.views}`)
    lines.push(`  ${timeLine(ms, PART_MS)}`)
    lines.push(`  longest page-helper call: ${ctx.partPages.longest?.line ?? 'none'}`)
    for (const w of measures.waits ?? []) lines.push(`  ${waitLine(w, w.now)}`)
    for (const [k, m] of Object.entries(measures))
      if (k === 'waits') continue
      else if (k === 'layers') lines.push(`  measured the top layer: ${m.readings} readings with a layer open, ${m.seconds} s with opening and closing, ${m.readings ? (m.seconds / m.readings).toFixed(2) : 0} s each`)
      else if (m?.againstGround) lines.push(`  measured ${k}: against the ground ${m.againstGround.min} to ${m.againstGround.max}:1, against the primary fill ${m.againstPrimary.min} to ${m.againstPrimary.max}:1`)
      else if (m) lines.push(`  measured ${k}: ${m.min} to ${m.max}:1`)
    if (failed) for (const l of Object.values(lights)) if (l.pass) Object.assign(l, { pass: false, detail: `the run failed (${failed.slice(0, 160)})` })
    for (const l of Object.values(lights)) l.surfaces = surfacesOf(ctx)
    for (const l of lines) log(l)
    return { ms, entry: { hash: part.hash, lights, measures, paintFree, textOnly, steps, ...(missed.length ? { unread: missed } : {}), ...(failed ? { failed } : {}) }, errors: ctx.errors }
  }
  const done = new Array(mine.length)
  const partTimes = {}
  try {
    const queue = startOrder(mine.map((p) => p.name)).map((n) => mine.findIndex((p) => p.name === n))
    let next = 0
    const worker = async () => {
      while (!cleanupFailed && next < queue.length) {
        const i = queue[next++]
        done[i] = await checkPart(mine[i])
      }
    }
    await Promise.all(Array.from({ length: Math.min(AT_ONCE, mine.length) }, worker))
    mine.forEach((part, i) => {
      if (!done[i]) return
      proof.parts[part.name] = done[i].entry
      proof.errors.push(...done[i].errors)
      partTimes[part.name] = done[i].ms
    })
  } finally {
    await browser.close()
    drop()
  }
  for (const r of refusals().slice(before)) proof.errors.push(`the wall refused ${r.what}, from ${r.at}`)
  // A group's proof goes to dist/proofs/, which no build makes (check/merge.mjs).
  mkdirSync(dirname(proofFile), { recursive: true })
  writeFileSync(proofFile, JSON.stringify(proof, null, 2) + '\n')
  // The job's final proof page shows its own parts and their followers.
  const next = names?.map((n) => order[order.indexOf(n) + 1]).filter(Boolean)
  const showNames = names ? [...names, ...next] : null
  await buildShowroom({ dir, out, proof: proofFile, quiet: true, showNames, plantCss: names ? plantCss : '' })
  for (const e of proof.errors) log(`error: ${e}`)
  log(nearLine(partTimes, PART_MS))
  const failedParts = Object.entries(proof.parts).filter(([, p]) => p.failed)
  log(`${Object.keys(proof.parts).length} part(s); ${failedParts.length ? `failed: ${failedParts.map(([n]) => n).join(', ')}` : 'every light on'}; ${proof.errors.length} page error(s)`)
  return { ok: !failedParts.length && !proof.errors.length, proof }
}
