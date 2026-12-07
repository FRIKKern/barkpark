// The slider's look (parts/slider/part.css): a solid thumb, one shape in every state. The thumb is one disc in the
// fill's colour with no hole in it (its ::before is a hairline edge, never a dot); hover and pressed only change its
// colour; the rail draws no edge. The colours themselves are read by the check in a browser.
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { discoverParts } from '../build/parts.mjs'

const slider = discoverParts(join(import.meta.dirname, '..', 'parts')).find((p) => p.name === 'slider')
const block = (css, head) => {
  const at = css.indexOf(head)
  if (at < 0) return null
  let depth = 0
  for (let i = css.indexOf('{', at); i < css.length; i++) {
    if (css[i] === '{') depth++
    if (css[i] === '}' && --depth === 0) return css.slice(css.indexOf('{', at) + 1, i)
  }
  return null
}
const decls = (body) => body.replace(/\/\*[\s\S]*?\*\//g, '').replace(/&[^{]*\{[^}]*\}/g, '').split(';').map((d) => d.trim()).filter(Boolean).map((d) => d.split(':')[0].trim())

// The walk over every part count (tests/counts.mjs) runs this in copies with no slider; there each case holds
// with nothing to read, since a skipped case counts as red there.
describe('the slider thumb', () => {
  const thumb = slider ? block(slider.css, '[data-slot="slider-thumb"] {') : ''
  it('is one solid disc in the fill colour, with no hole: its ::before is a hairline edge with no fill', () => {
    if (!slider) return
    expect(thumb).toMatch(/--bark-slider-thumb: var\(--bark-slider-fill\);/)
    expect(thumb).toMatch(/background: var\(--bark-slider-thumb\);/)
    expect(thumb).toMatch(/\n\s*border: 0;/)
    const before = block(thumb, '&::before {')
    expect(before).toMatch(/border: 1px solid var\(--ui-background\);/)
    expect(before).not.toMatch(/(^|[;\s])background(-color|-image)?\s*:/)
  })
  it('changes only its colour under the pointer and while dragged, never its shape or size', () => {
    if (!slider) return
    for (const head of ['&:hover:not([data-disabled], [data-readonly]) {', '&[data-dragging]:not([data-disabled], [data-readonly]) {'])
      expect(decls(block(thumb, head))).toEqual(['--bark-slider-thumb'])
  })
  it('sits on a rail with no edge', () => {
    if (!slider) return
    expect(block(slider.css, '[data-slot="slider-track"] {')).toMatch(/\n\s*border: 0;/)
  })
})
