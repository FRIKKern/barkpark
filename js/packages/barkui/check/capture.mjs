// The one capture the check reads pixels from: every capture of the page under test and of the reference page.
// A capture is a read of the look, so it passes the same door as every other: the page comes to rest inside the
// bound, or the capture is red by name (still, in probes.mjs).

import { deflateSync, inflateSync } from 'node:zlib'
import { checkPage, limit, withPageCleanup } from './limit.mjs'
import { REST_WAIT_MS } from './probes.mjs'

// The isolated world waits for rest before the call. Each sample then waits a frame and settles again.
const TILED_RESTORE_SAMPLES = 11
const CAPTURE_SAMPLE_TIMEOUT_MS = REST_WAIT_MS + 1000
const TILED_PLACEMENT_TIMEOUT_MS = REST_WAIT_MS + 2 * CAPTURE_SAMPLE_TIMEOUT_MS
const TILED_RESTORE_TIMEOUT_MS = REST_WAIT_MS + TILED_RESTORE_SAMPLES * CAPTURE_SAMPLE_TIMEOUT_MS
const SCREENSHOT_TIMEOUT_MS = 30000
const screenshot = (page, options) =>
  limit(() => page.screenshot({ ...options, scale: 'device', caret: 'initial', timeout: 0 }), SCREENSHOT_TIMEOUT_MS, 'capturing a screenshot', page)

/** How many times a capture is taken before the check gives up on it: the first and two more. */
export const TRIES = 3
const shots = { taken: 0, again: 0, moved: 0, pieces: 0, ms: 0 }
/** The run's line: how many captures were taken again because the page moved while they were taken, as a shot of the
    view or with a box placed against the view in the clip, how many full-page ones moved with no such box in the
    clip and were read as taken, and how many were taken in pieces of the view. */
export const captureSentence = () =>
  `capture: ${shots.taken} captures, ${shots.again} taken again (the page moved during a shot of the view, or during a full-page shot with a box placed against the view in the clip), ${shots.moved} moved during a full-page shot with no such box in the clip and read as taken, ${shots.pieces} taken in pieces of the view (a clip beyond the view with a box placed against the view in it), in ${(shots.ms / 1000).toFixed(1)} s`

/** Whether a box placed against the view (position fixed or sticky, or inside one) is drawn in `c` where it lies in
    the view: what the browser draws at every 8th pixel of the clip inside the view, and the boxes that hold it, are
    asked for their position. Only what is drawn is asked, so a box the browser skips (a closed details' content) is
    not brought up to date by the question. Runs in the check's world; it is sent alone. */
function pinnedIn(c) {
  const [l, t] = [Math.max(c.x, scrollX), Math.max(c.y, scrollY)]
  const [r, b] = [Math.min(c.x + c.w, scrollX + innerWidth), Math.min(c.y + c.h, scrollY + innerHeight)]
  const hit = new Set()
  for (let y = t; y < b; y += 8) for (let x = l; x < r; x += 8) for (const n of document.elementsFromPoint(x - scrollX, y - scrollY)) hit.add(n)
  const placed = (n) => n && (['fixed', 'sticky'].includes(getComputedStyle(n).position) || placed(n.parentElement))
  return [...hit].some(placed)
}

/** A PNG (base64) of `clip` on `page`, once `world` (the check's own isolated world of that page) finds it at rest.
    Playwright keeps the page's pixel ratio (a capture from a CDP session of our own resets the emulated ratio to 1
    for everything after it), and is told to leave the caret alone, so it adds no style of its own to the page: the
    check hides the caret itself, from its own world (caret in drawn.mjs).
    A whole-pixel clip that lies inside the view, on a page drawn at its own scale, is taken as the view shows it.
    A full-page capture can move the page by itself (Chromium's does from most scroll spots at
    phone width, with focus in a text box or not, the same way from the same spot every time), and a shot of the
    view leaves the page where it is. A clip that reaches beyond the view, or one on a page the phone shows zoomed out
    (a page with no viewport width of its own, as the reference tab is), needs the full page: a shot of a zoomed view
    is drawn at the zoom. So does a page's first shot: until a page has been drawn once for a full-page shot, a shot
    of its view can draw its text otherwise. Either way the page goes back to the scroll it had before the capture,
    and comes to rest there, before anything reads it again. A full-page capture draws the page where it lies on the
    page, so a move leaves it as it is, but a box placed against the view (position fixed or sticky) is drawn where
    the move put it: a capture during which the page moved with such a box in the clip is not read but taken again,
    up to TRIES times, and then the capture is red by name as the check's own. A shot of the view draws the view
    wherever the move put it, so one taken when the page moved after the view was read, whatever is in the clip, is
    taken again the same way.
    A clip with whole-pixel edges that reaches beyond the view with such a box in it (an open list over a stage taller
    than the phone's view), on a page drawn once at its own scale, is not taken as a full-page shot at all: that shot moves the page
    the same way on every try, and lays the page out in a view as tall as the page while it is taken, so a box placed
    against the view can stand elsewhere in it. It is taken in pieces of the view (inPieces), each a shot of the view
    under the same guard, and drawn into one picture; when that is not sound, it is taken as a full-page shot. */
export async function capture(page, world, clip) {
  for (const [name, value] of [['left edge', clip.x], ['top edge', clip.y], ['width', clip.w], ['height', clip.h]]) {
    if (!Number.isFinite(value)) {
      throw new Error(`the check could not read (not a fault of the part): the capture's ${name} is ${String(value)}. It must be a finite number`)
    }
  }
  // Chromium can round a side under one CSS pixel to zero and take a shot without the clip.
  if (clip.w < 1 || clip.h < 1) {
    throw new Error(`the check could not read (not a fault of the part): the capture clip is ${clip.w} by ${clip.h} CSS pixels. Each side must be at least one CSS pixel`)
  }
  await world((_, mark) => window.__barkCheck.still('a capture', mark))
  // The view as the screen shows it (the visual viewport, without scrollbars): what a shot of the view draws.
  const [left, top, vx, vy, vw, vh, zoom, drawn, pageW, pageH] = await world(() => {
    const v = visualViewport
    // Measure the page the same way Playwright does for a full-page shot.
    const { body, documentElement: root } = document
    const w = Math.max(body?.scrollWidth ?? 0, root.scrollWidth, body?.offsetWidth ?? 0, root.offsetWidth, body?.clientWidth ?? 0, root.clientWidth)
    const h = Math.max(body?.scrollHeight ?? 0, root.scrollHeight, body?.offsetHeight ?? 0, root.offsetHeight, body?.clientHeight ?? 0, root.clientHeight)
    return [scrollX, scrollY, v.pageLeft, v.pageTop, v.width, v.height, v.scale, window.__barkFullShot === true, w, h]
  })
  const sideInsidePage = (start, size, edge) => {
    if (start < 0) return Math.max(0, Math.min(start + size, edge))
    return Math.max(0, Math.min(size, edge - start))
  }
  const w = sideInsidePage(clip.x, clip.w, pageW)
  const h = sideInsidePage(clip.y, clip.h, pageH)
  if (w < 1 || h < 1) {
    throw new Error(`the check could not read (not a fault of the part): the capture is ${w} by ${h} CSS pixels inside the page. Each side must be at least one CSS pixel`)
  }
  // Playwright rounds the dimensions of a shot of the view before Chromium takes it.
  const wholeSize = Number.isInteger(clip.w) && Number.isInteger(clip.h)
  const inView = wholeSize && drawn && zoom === 1 && clip.x >= vx && clip.y >= vy && clip.x + clip.w <= vx + vw && clip.y + clip.h <= vy + vh
  // Playwright reads a clip on the full page from the page's corner, and a clip of the view from the view's.
  const shot = inView
    ? { clip: { x: clip.x - vx, y: clip.y - vy, width: clip.w, height: clip.h }, fullPage: false }
    : { clip: { x: clip.x, y: clip.y, width: clip.w, height: clip.h }, fullPage: true }
  checkPage(page)
  shots.taken++
  // In pieces while that is sound; `first` is where the boxes placed against the view stood on the first try in
  // pieces, which every later one is held to.
  // A fractional edge would give one of the pieces a fractional size.
  const wholeClip = wholeSize && Number.isInteger(clip.x) && Number.isInteger(clip.y)
  let pieces = wholeClip && !inView && drawn && zoom === 1 && (await world(pinnedIn, clip))
  const first = {}
  for (let n = 1; ; n++) {
    let moved
    if (pieces) {
      const t = performance.now()
      const got = await inPieces(page, world, clip, [left, top], first)
      checkPage(page)
      shots.ms += performance.now() - t
      if (got.unsound) {
        // Not sound in pieces: this try and the ones left are full-page ones, under the same guard.
        pieces = false
        n--
        continue
      }
      if (got.png) {
        shots.pieces++
        return got.png
      }
      moved = got
    } else {
      const png = await screenshot(page, shot)
      if (!inView && !drawn) await world(() => (window.__barkFullShot = true))
      const was = await world(async ([left, top], mark) => {
        if (scrollX === left && scrollY === top) return null
        const was = [scrollX, scrollY]
        scrollTo({ left, top, behavior: 'instant' })
        await window.__barkCheck.still('the page after a capture', mark)
        return was
      }, [left, top])
      if (!was) return png.toString('base64')
      if (!inView && !(await world(pinnedIn, clip))) {
        checkPage(page)
        shots.moved++
        return png.toString('base64')
      }
      moved = { was }
    }
    if (n === TRIES) {
      if (moved.stood) throw new Error(`the check could not read (not a fault of the part): the capture was taken ${TRIES} times, and the last time, taken in pieces of the view, a box placed against the view stood elsewhere once the page was put back: ${moved.stood}`)
      throw new Error(`the check could not read (not a fault of the part): the page moved during the capture ${TRIES} times, from scroll ${left}, ${top} to ${moved.was.join(', ')}`)
    }
    checkPage(page)
    shots.again++
  }
}

/** The first full-page shot can change how the browser lays out and draws the stage. Take it once and
    discard it so the readings that follow use the layout and paint they will be compared against. */
export async function primeCapture(page, world, stage, who) {
  const clip = await world(async ([selector, who], mark) => {
    await window.__barkCheck.still(who, mark)
    if (window.__barkFullShot === true) return null
    const r = document.querySelector(selector)?.getBoundingClientRect()
    if (!r) return null
    const [x, y] = [Math.floor(r.left + scrollX), Math.floor(r.top + scrollY)]
    return { x, y, w: Math.max(1, Math.ceil(r.right + scrollX) - x), h: Math.max(1, Math.ceil(r.bottom + scrollY) - y) }
  }, [stage, who])
  if (!clip) return
  await capture(page, world, clip)
  await world((who, mark) => window.__barkCheck.still(who, mark), who)
}

// Read the ink against the control's ground, inside a square centred on the control.
export async function captureInk(page, part, { selector, size }) {
  const world = page.barkCheck
  const stage = `[data-part="${part}"]`
  await primeCapture(page, world, stage, 'an ink reading')
  const reading = await world(([stage, sel, side]) => {
    const el = document.querySelector(stage)?.querySelector(sel)
    if (!el?.checkVisibility()) return null
    const r = el.getBoundingClientRect()
    if (r.width < side || r.height < side) return null
    const x = Math.round(r.left + scrollX + (r.width - side) / 2)
    const y = Math.round(r.top + scrollY + (r.height - side) / 2)
    return { clip: { x, y, w: side, h: side }, ground: window.__barkCheck.effectiveBg(el).slice(0, 3) }
  }, [stage, selector, size])
  if (!reading) throw new Error(`${selector} has no visible ${size}px square to read`)
  const { w, h, bpp, px } = readPng(await capture(page, world, reading.clip))
  // The drawn reading also uses a difference of more than 16 in a channel to count a pixel as ink.
  return Array.from({ length: w * h }, (_, i) => reading.ground.some((channel, c) => Math.abs(px[i * bpp + c] - channel) > 16))
}

/** One try at `clip` in pieces of the view, the page at `at` (its scroll, at rest) when it starts and again, at rest,
    when it ends, whatever comes of it. The clip is cut along the view's edges and then every view's height (and
    width) from them, so each piece fits in the view: the pieces inside the view are shot first, where the page is;
    for each other piece the page is scrolled to put it in the view, and comes to rest there. A box placed against the
    view (position fixed or sticky, the top layer's boxes among them) is drawn where the scroll puts it, so before a
    shot, a frame after the scroll, each is read where it stands now and where it stood at
    `at`: one that stands where it stood is drawn as it is; one that has moved is drawn nowhere in the piece where it
    did not stand, by hiding the top layer's boxes (hideLayers, layers.mjs) for that piece and the ones after it, the
    one kind of such box the check hides, drawn again before the page goes back;
    and the try is not sound (`unsound`) when a box that has moved stood in the piece, or is not of the top layer and
    stands in it now, or the top layer would be hidden over one that stands where it stood. A shot of a piece during
    which the page moved is not read: the try ends with the scroll seen (`was`). Once the page is back at `at` and
    every box placed against the view has stood still for a frame, each stands where it stood on the first try (`first`), and the same top-layer boxes are
    open, or the try ends naming the box (`stood`). Otherwise the pieces are drawn into one PNG of the clip (`png`). */
async function inPieces(page, world, clip, at, first) {
  const plan = await world(async ([c, at, keep, restoreSamples]) => {
    const h = window.__barkCheck
    const v = visualViewport
    if (v.scale !== 1 || window.__barkFullShot !== true) return { unsound: 'the view is zoomed or not yet drawn' }
    if (scrollX !== at[0] || scrollY !== at[1]) return { was: [scrollX, scrollY] }
    const root = document.documentElement
    if (c.x < 0 || c.y < 0 || c.x + c.w > root.scrollWidth || c.y + c.h > root.scrollHeight) return { unsound: 'the clip reaches beyond the page' }
    const name = (el) => h.describe(el).replace(/\s+/g, ' ')
    const where = (s) => (s ? `${s.x}, ${s.y} to ${s.r}, ${s.b}` : 'nowhere')
    // What the browser draws, walked from the root: an element with no box (display none) holds nothing drawn,
    // nor do a closed details' content and what content-visibility skips. Only what is drawn is asked for its style
    // or its box, so a box the browser skips is not brought up to date by the question (a style brought up to date
    // can start a transition of the page's own).
    const drawn = (el, each) => {
      const s = getComputedStyle(el)
      if (s.display === 'none' || each(el, s) === false || s.contentVisibility !== 'visible') return
      for (const c of el.children) if (!(el.localName === 'details' && !el.open && c !== el.querySelector(':scope > summary'))) drawn(c, each)
    }
    // Every box placed against the view that holds no other (its own boxes go with it), and where it and all it
    // holds stand on the page.
    const roots = () => {
      const out = []
      drawn(root, (el, s) => (['fixed', 'sticky'].includes(s.position) ? (out.push(el), false) : true))
      return out
    }
    const stands = (el) => {
      let s = null
      drawn(el, (n) => {
        const r = n.getBoundingClientRect()
        // A box of a pixel or less draws next to nothing (a status only a screen reader hears).
        if (r.width * r.height <= 1) return
        const p = { x: r.left + scrollX, y: r.top + scrollY, r: r.right + scrollX, b: r.bottom + scrollY }
        s = s ? { x: Math.min(s.x, p.x), y: Math.min(s.y, p.y), r: Math.max(s.r, p.r), b: Math.max(s.b, p.b) } : p
      })
      return s
    }
    // A backdrop is drawn over the whole view, wherever it is; the check hides one drawn in a colour alone.
    const backdrop = () => {
      for (const b of document.querySelectorAll(h.TOP)) {
        const s = getComputedStyle(b, '::backdrop')
        if (s.backgroundImage !== 'none' || s.backdropFilter !== 'none' || s.filter !== 'none' || s.boxShadow !== 'none') return 'other'
        if (s.backgroundColor !== 'rgba(0, 0, 0, 0)') return 'colour'
      }
      return null
    }
    const same = (a, b) => (!a && !b) || Boolean(a && b && Math.abs(a.x - b.x) < 0.01 && Math.abs(a.y - b.y) < 0.01 && Math.abs(a.r - b.r) < 0.01 && Math.abs(a.b - b.b) < 0.01)
    const meets = (a, p) => Boolean(a && a.x < p.x + p.w && p.x < a.r && a.y < p.y + p.h && p.y < a.b)
    const opened = (then, here) => {
      const gone = then.open.find((b) => !here.open.includes(b)) ?? here.open.find((b) => !then.open.includes(b))
      return gone ? `${name(gone)} is ${here.open.includes(gone) ? 'open' : 'closed'}` : null
    }
    // What differs between two reads for the capture: a top-layer box opened or closed, or a box placed against
    // the view, in the clip in either read, that stands elsewhere, is placed no longer or is new.
    const stood = (then, here) => {
      const gone = opened(then, here)
      if (gone) return `${gone} now`
      for (const [i, el] of then.boxes.entries()) {
        const j = here.boxes.indexOf(el)
        const there = j < 0 ? null : here.at[j]
        if (!meets(then.at[i], c) && !meets(there, c)) continue
        if (j < 0) return `${name(el)} is no longer placed against the view`
        if (!same(then.at[i], there)) return `${name(el)} stood at ${where(then.at[i])} and stands at ${where(there)}`
      }
      const added = here.boxes.find((el, j) => !then.boxes.includes(el) && meets(here.at[j], c))
      return added ? `${name(added)} is new` : null
    }
    // The boxes placed against the view are found once a try, where the page is at rest; each read after that asks
    // where they stand.
    const boxes = roots()
    const read = () => ({ boxes, at: boxes.map(stands), open: [...document.querySelectorAll(h.TOP)], backdrop: backdrop() })
    // A scroll's event comes a frame after it, and a script may place a box a frame after a scroll: a read after a
    // scroll waits a frame and for the page at rest.
    const settled = async (mark) => {
      mark?.('waiting for a frame')
      await new Promise((r) => requestAnimationFrame(r))
      await h.still('a capture in pieces of the view', mark)
      mark?.('function')
    }
    const now = async (mark) => {
      await settled(mark)
      return read()
    }
    // Once the page is back: the boxes where they stood on the first try, or, if they stand elsewhere, once they
    // have stood still for a frame.
    const steady = async (first, mark) => {
      let was = await now(mark)
      if (!stood(first, was)) return was
      for (let i = 1; i < restoreSamples; i++) {
        const here = await now(mark)
        if (!stood(was, here) && was.backdrop === here.backdrop) return here
        was = here
      }
      return was
    }
    const here = read()
    // The boxes as they stood on this capture's first try in pieces; a capture before this one kept its own.
    window.__barkPieces = { now, steady, settled, same, meets, opened, stood, name, hiding: false, first: keep ? here : window.__barkPieces.first }
    const differs = stood(window.__barkPieces.first, here)
    if (differs) return { stood: differs }
    if (here.backdrop === 'other') return { unsound: 'a backdrop drawn other than in a colour alone' }
    // The cuts along one axis: the clip's ends, and the view's edge and every step of the view's size from it.
    const cuts = (lo, hi, edge, step) => {
      const out = [lo, hi]
      for (let p = edge + Math.ceil((lo - edge) / step) * step; p < hi; p += step) if (p > lo) out.push(p)
      return out.sort((a, b) => a - b)
    }
    const view = { x: Math.ceil(v.pageLeft), y: Math.ceil(v.pageTop) }
    const [w, hgt] = [Math.floor(v.pageLeft + v.width) - view.x, Math.floor(v.pageTop + v.height) - view.y]
    if (w < 1 || hgt < 1) return { unsound: 'the view has no whole pixel' }
    const xs = cuts(c.x, c.x + c.w, view.x, w)
    const ys = cuts(c.y, c.y + c.h, view.y, hgt)
    const pieces = []
    for (let j = 1; j < ys.length; j++)
      for (let i = 1; i < xs.length; i++) {
        const p = { x: xs[i - 1], y: ys[j - 1], w: xs[i] - xs[i - 1], h: ys[j] - ys[j - 1] }
        p.home = p.x >= view.x && p.y >= view.y && p.x + p.w <= view.x + w && p.y + p.h <= view.y + hgt
        pieces.push(p)
      }
    return { pieces, view: [v.pageLeft, v.pageTop], most: [root.scrollWidth - innerWidth, root.scrollHeight - innerHeight], hidden: h.layersHidden?.() ?? false }
  }, [clip, at, !first.kept, TILED_RESTORE_SAMPLES])
  first.kept ||= Boolean(plan.pieces || plan.stood)
  if (plan.unsound || plan.was || plan.stood) return plan
  const taken = []
  let ended = null
  await withPageCleanup(page, async () => {
    // The pieces inside the view first, where the page is; then each other one.
    for (const p of [...plan.pieces.filter((p) => p.home), ...plan.pieces.filter((p) => !p.home)]) {
      const place = p.home
        ? { view: plan.view }
        : await world(async ([p, most, hidden], mark) => {
            const h = window.__barkCheck
            const k = window.__barkPieces
            const v = visualViewport
            // Along each axis the page keeps its scroll if the piece fits there, and is otherwise scrolled to it.
            const to = (lo, size, from, span, most) => (lo >= from && lo + size <= from + span ? from : Math.max(0, Math.min(lo, most)))
            scrollTo({ left: to(p.x, p.w, v.pageLeft, v.width, most[0]), top: to(p.y, p.h, v.pageTop, v.height, most[1]), behavior: 'instant' })
            const here = await k.now(mark)
            if (p.x < v.pageLeft || p.y < v.pageTop || p.x + p.w > v.pageLeft + v.width || p.y + p.h > v.pageTop + v.height) return { unsound: 'a piece does not fit in the view' }
            const then = k.first
            const gone = k.opened(then, here)
            if (gone) return { stood: `${gone} once the page is scrolled for a piece` }
            let [hide, show] = [here.backdrop === 'colour', false]
            for (const [j, el] of here.boxes.entries()) {
              const i = then.boxes.indexOf(el)
              const was = i < 0 ? null : then.at[i]
              if (k.same(was, here.at[j])) {
                if (k.meets(here.at[j], p) && el.matches(h.TOP)) show = true
                continue
              }
              if (k.meets(was, p)) return { unsound: `${k.name(el)} stood in a piece and is elsewhere once the page is scrolled to it` }
              if (!k.meets(here.at[j], p)) continue
              if (!el.matches(h.TOP)) return { unsound: `${k.name(el)}, placed against the view, stands in a piece once the page is scrolled to it` }
              hide = true
            }
            // Once hidden for a piece, the top layer stays hidden for the pieces after it, and is drawn again before
            // the page goes back.
            hide &&= !hidden
            if (show && (k.hiding || hide)) return { unsound: 'the top layer would be hidden over a box that stands where it stood' }
            if (hide && !k.hiding) {
              h.hideLayers(true)
              k.hiding = true
              await k.settled(mark)
            }
            return { view: [v.pageLeft, v.pageTop], scroll: [scrollX, scrollY] }
          }, [p, plan.most, plan.hidden], TILED_PLACEMENT_TIMEOUT_MS, 'placing a capture tile')
      if (place.unsound || place.stood) {
        ended = place
        break
      }
      const png = await screenshot(page, { clip: { x: p.x - place.view[0], y: p.y - place.view[1], width: p.w, height: p.h }, fullPage: false })
      const was = await world((scroll) => (scrollX === scroll[0] && scrollY === scroll[1] ? null : [scrollX, scrollY]), place.scroll ?? at)
      if (was) {
        ended = { was }
        break
      }
      taken.push({ ...p, png: png.toString('base64') })
    }
  }, async () => {
    // The page back where it was, at rest, and every box placed against the view where it stood on the first try.
    const back = await world(async (at, mark) => {
      const k = window.__barkPieces
      if (k.hiding) {
        window.__barkCheck.hideLayers(false)
        k.hiding = false
      }
      if (scrollX !== at[0] || scrollY !== at[1]) scrollTo({ left: at[0], top: at[1], behavior: 'instant' })
      return k.stood(k.first, await k.steady(k.first, mark))
    }, at, TILED_RESTORE_TIMEOUT_MS, 'restoring scroll after a tiled capture')
    if (back && !ended?.was) ended = { stood: back }
  })
  if (ended) return ended
  // The pieces drawn into one picture of the clip, at the scale they were taken at.
  return { png: join(clip, taken) }
}

// PNG, as the browser writes a shot: 8 bits a channel, RGB or RGBA, not interlaced. The pieces are read and the
// picture written here, byte for byte, with the colour chunks of the first piece, so the picture reads as a shot does.
const CRC = Array.from({ length: 256 }, (_, n) => {
  let c = n
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
  return c >>> 0
})
const crc = (b) => {
  let c = 0xffffffff
  for (const x of b) c = CRC[(c ^ x) & 255] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}
const COLOUR = ['sRGB', 'gAMA', 'cHRM', 'iCCP']
export function readPng(b64) {
  const buf = Buffer.from(b64, 'base64')
  const chunks = []
  for (let i = 8; i < buf.length; ) {
    const n = buf.readUInt32BE(i)
    chunks.push({ type: buf.toString('latin1', i + 4, i + 8), data: buf.subarray(i + 8, i + 8 + n) })
    i += 12 + n
  }
  const head = chunks.find((c) => c.type === 'IHDR').data
  const [w, h, depth, type, laced] = [head.readUInt32BE(0), head.readUInt32BE(4), head[8], head[9], head[12]]
  if (depth !== 8 || ![2, 6].includes(type) || laced) throw new Error(`the check could not read (not a fault of the part): a shot of the view is a PNG of ${depth} bits, colour type ${type}${laced ? ', interlaced' : ''}, which a capture in pieces does not join`)
  const bpp = type === 6 ? 4 : 3
  const raw = inflateSync(Buffer.concat(chunks.filter((c) => c.type === 'IDAT').map((c) => c.data)))
  const stride = w * bpp
  const px = Buffer.alloc(stride * h)
  for (let y = 0; y < h; y++) {
    const [f, src, dst] = [raw[y * (stride + 1)], y * (stride + 1) + 1, y * stride]
    for (let x = 0; x < stride; x++) {
      const a = x >= bpp ? px[dst + x - bpp] : 0
      const b = y ? px[dst - stride + x] : 0
      const c = x >= bpp && y ? px[dst - stride + x - bpp] : 0
      let v = raw[src + x]
      if (f === 1) v += a
      else if (f === 2) v += b
      else if (f === 3) v += (a + b) >> 1
      else if (f === 4) {
        const p = a + b - c
        const [pa, pb, pc] = [Math.abs(p - a), Math.abs(p - b), Math.abs(p - c)]
        v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c
      }
      px[dst + x] = v & 255
    }
  }
  return { w, h, type, bpp, px, colour: chunks.filter((c) => COLOUR.includes(c.type)) }
}
function join(clip, pieces) {
  const read = pieces.map((p) => readPng(p.png))
  const [{ type, bpp, colour }] = read
  const k = read[0].w / pieces[0].w
  const [W, H] = [Math.round(clip.w * k), Math.round(clip.h * k)]
  const rows = Buffer.alloc((W * bpp + 1) * H)
  for (const [i, p] of pieces.entries()) {
    const r = read[i]
    if (r.type !== type) throw new Error('the check could not read (not a fault of the part): the shots of a capture in pieces are PNGs of two colour types')
    const [x0, y0] = [Math.round((p.x - clip.x) * k), Math.round((p.y - clip.y) * k)]
    for (let y = 0; y < r.h && y0 + y < H; y++) r.px.copy(rows, (y0 + y) * (W * bpp + 1) + 1 + x0 * bpp, y * r.w * bpp, Math.min(r.w, W - x0) * bpp + y * r.w * bpp)
  }
  const chunk = (t, data) => {
    const body = Buffer.concat([Buffer.from(t, 'latin1'), data])
    const out = Buffer.alloc(body.length + 8)
    out.writeUInt32BE(data.length, 0)
    body.copy(out, 4)
    out.writeUInt32BE(crc(body), body.length + 4)
    return out
  }
  const head = Buffer.alloc(13)
  head.writeUInt32BE(W, 0)
  head.writeUInt32BE(H, 4)
  head[8] = 8
  head[9] = type
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', head),
    ...colour.map((c) => chunk(c.type, c.data)),
    chunk('IDAT', deflateSync(rows, { level: 1 })),
    chunk('IEND', Buffer.alloc(0)),
  ]).toString('base64')
}
