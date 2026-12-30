// The part's lights use its own page. Check for paint from the stages hidden there on the job's original page,
// comparing the same stage at the same scroll with and without the other stages' paint.
import { capture, readPng } from './capture.mjs'
import { closePage } from './limit.mjs'
import { otherStages } from './part-page.mjs'
import { open, view } from './proofs.mjs'
import { TOLERANCE } from './stage-tolerance.mjs'
import { viewList } from './view-pages.mjs'

export { TOLERANCE } from './stage-tolerance.mjs'

const VIEWS = [{ width: 1440, height: 900 }, { width: 390, height: 844, mobile: true }]

/** Pixels of `a` and `b`, two shots of one clip (readPng), whose largest channel difference passes `tolerance`:
    how many, the largest difference, and the box they span in shot pixels. Null when none does. */
export function paintedOver(a, b, tolerance = TOLERANCE) {
  if (a.w !== b.w || a.h !== b.h || a.bpp !== b.bpp) return { count: a.w * a.h, most: 255, box: [0, 0, a.w - 1, a.h - 1] }
  let count = 0
  let most = 0
  const box = [a.w, a.h, -1, -1]
  for (let y = 0; y < a.h; y++) {
    for (let x = 0; x < a.w; x++) {
      const o = (y * a.w + x) * a.bpp
      const d = Math.max(Math.abs(a.px[o] - b.px[o]), Math.abs(a.px[o + 1] - b.px[o + 1]), Math.abs(a.px[o + 2] - b.px[o + 2]))
      if (d <= tolerance) continue
      count++
      if (d > most) most = d
      if (x < box[0]) box[0] = x
      if (y < box[1]) box[1] = y
      if (x > box[2]) box[2] = x
      if (y > box[3]) box[3] = y
    }
  }
  return count ? { count, most, box } : null
}

export async function stageOverlap(ctx, order, skins) {
  const others = otherStages(order, ctx.part)
  if (!others.length) return null
  const stages = `:is(${others.map((name) => `#part-${name}`).join(', ')})`
  // Opacity keeps every stage's layout in place and takes out its shadows, decorations and fixed descendants.
  // An open box in the top layer escapes its ancestor's opacity, so take out its paint and backdrop too.
  const css = `@layer barkui-check {
    ${stages}, ${stages} :is(:modal, :popover-open), ${stages} ::backdrop { opacity: 0 !important; }
  }`
  for (const options of VIEWS) {
    const page = await open(ctx, options)
    try {
      const world = page.barkCheck
      const shot = (clip) => capture(page, world, clip)
      // The first full-page shot can change the layout on a phone. Take it before measuring a clip.
      await shot({ x: 0, y: 0, w: 1, h: 1 })
      for (const { skin, scheme } of viewList(skins)) {
        await view(page, skin, scheme)
        const where = `${ctx.part}'s stage at ${options.width}px in ${skin} ${scheme}`
        let compared = 0
        for (let from = 0; ;) {
          const clip = await world(stageClip, { name: ctx.part, from })
          if (!clip) break
          const drawn = await shot(clip)
          await unpaint(world, css)
          const without = await shot(clip)
          await unpaint(world, '')
          const over = drawn === without ? null : paintedOver(readPng(drawn), readPng(without))
          compared++
          if (over) {
            // These views use a device pixel ratio of 1, so shot pixels translate directly to page coordinates.
            const [x0, y0, x1, y1] = over.box.map((n, i) => n + (i % 2 ? clip.y : clip.x))
            const { painter, top } = await world(paintAt, { stages, x: (x0 + x1 + 1) / 2, y: (y0 + y1 + 1) / 2 })
            const source = painter ? `${painter}'s stage` : 'another stage'
            return `${source} paints over ${where}: ${over.count} pixel${over.count === 1 ? '' : 's'} change by up to ${over.most} of 255, more than ${TOLERANCE}, at page coordinates (${x0}, ${y0}) to (${x1}, ${y1}) (viewport top at page y ${top})`
          }
          if (clip.last) break
          from += clip.h
        }
        if (!compared) return `the overlap check compared no visible clips of ${where}`
      }
    } finally {
      await closePage(page)
    }
  }
  return null
}

/** A hit on the drawn page can identify the painter. Paint can also come from outside the hit stack, such as a shadow. */
function paintAt({ stages, x, y }) {
  const hit = document.elementsFromPoint(x - scrollX, y - scrollY)
  const stage = hit.map((el) => el.closest(stages)).find(Boolean)
  return { painter: stage?.id.slice('part-'.length), top: scrollY }
}

/** Read only the stage inside the viewport, bringing the next slice into view if the stage is tall. */
async function stageClip({ name, from }, mark) {
  const stage = document.querySelector(`.sr-stage[data-part="${name}"]`)
  const top = Math.floor(stage.getBoundingClientRect().top + scrollY)
  scrollTo({ top: top + from, left: 0, behavior: 'instant' })
  const h = window.__barkCheck
  await h.frame(mark)
  await h.still('bringing the stage into view', mark)
  const r = stage.getBoundingClientRect()
  const v = visualViewport
  const x = Math.ceil(Math.max(r.left + scrollX, v.pageLeft))
  const y = Math.ceil(Math.max(top + from, r.top + scrollY, v.pageTop))
  const right = Math.floor(Math.min(r.right + scrollX, v.pageLeft + v.width))
  const bottom = Math.floor(r.bottom + scrollY)
  const end = Math.floor(Math.min(bottom, v.pageTop + v.height))
  if (right <= x || end <= y) return null
  return { x, y, w: right - x, h: end - y, last: end === bottom }
}

const unpaint = (world, css) => world((text) => {
  const h = window.__barkCheck
  const sheet = h.stagesUnpainted ??= document.createElement('style')
  h.restyle('the other stages unpainted or drawn again', () => {
    if (text) {
      sheet.textContent = text
      document.head.prepend(sheet)
    } else sheet.remove()
  })
}, css)
