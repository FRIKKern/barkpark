// The part's lights use its own page. Check for paint from the stages hidden there on the job's original page,
// comparing the same stage at the same scroll with and without the other stages' paint.
import { capture, readPng } from './capture.mjs'
import { otherStages } from './part-page.mjs'
import { open, view } from './proofs.mjs'
import { viewList } from './view-pages.mjs'

const VIEWS = [{ width: 1440, height: 900 }, { width: 390, height: 844, mobile: true }]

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
        for (let from = 0; ;) {
          const clip = await world(stageClip, { name: ctx.part, from })
          if (!clip) break
          const drawn = await shot(clip)
          await unpaint(world, css)
          const without = await shot(clip)
          await unpaint(world, '')
          if (drawn !== without && !readPng(drawn).px.equals(readPng(without).px)) {
            return `another stage paints over ${ctx.part}'s stage at ${options.width}px in ${skin} ${scheme}`
          }
          if (clip.last) break
          from += clip.h
        }
      }
    } finally {
      await page.context().close()
    }
  }
  return null
}

/** Read only the stage inside the viewport, bringing the next slice into view if the stage is tall. */
async function stageClip({ name, from }) {
  const stage = document.querySelector(`.sr-stage[data-part="${name}"]`)
  const top = Math.floor(stage.getBoundingClientRect().top + scrollY)
  scrollTo({ top: top + from, left: 0, behavior: 'instant' })
  const h = window.__barkCheck
  await h.frame()
  await h.still('bringing the stage into view')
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
