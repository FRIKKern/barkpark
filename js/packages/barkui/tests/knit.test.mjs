// The knit corner (docs/decisions/0009-knit-corner.md): base.css names the knit boxes in each rule that cuts them,
// rings them, lifts the cut in forced colours or takes it off (the smooth corner). A box in one list and not another
// would be cut with no ring, or stay knit on a smooth page.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'
import { inPartsLayer } from '../build/css-lint.mjs'
import { LAYERS } from '../build/dist.mjs'
import { pinStates, tokensPath } from '../build/showroom.mjs'
import { cascade, readSheet } from './dist-cascade.mjs'

const css = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const lists = [...css.matchAll(/:(?:where|is)\(\s*((?:\[data-slot="[^"]+"\][^,)]*,\s*)+\[data-slot="[^"]+"\][^,)]*?)\s*\)/g)].map((m) =>
  m[1].split(',').map((s) => s.trim()).sort(),
)

describe('the knit boxes in css/base.css', () => {
  it('are one list in the cut, the forced-colours lift, the ring, its forced-colours rule and the smooth corner', () => {
    expect(lists.length).toBe(5)
    for (const list of lists) expect(list).toEqual(lists[0])
    expect(lists[0]).toContain('[data-slot="button"]')
    expect(lists[0]).toContain('[data-slot="combobox-input"]')
    expect(lists[0]).toContain('[data-slot="combobox-trigger"]')
  })
  it('steps in by one token that one switch sets, soft by default', () => {
    expect(css).toMatch(/:root,\s*\[data-corner="soft"\] \{ --bark-corner: 4px; --bark-corner-step: 2px; \}/)
    for (const [name, reach] of [['stitch', '2px'], ['round', '6px'], ['square', '0px']])
      expect(css).toContain(`[data-corner="${name}"] { --bark-corner: ${reach};`)
  })
  it('has a fifth corner that is not knit: smooth, rounded and uncut, and no other', () => {
    const names = new Set([...css.matchAll(/\[data-corner="(\w+)"\]/g)].map((m) => m[1]))
    expect([...names].sort()).toEqual(['round', 'smooth', 'soft', 'square', 'stitch'])
    expect(css).toMatch(/@scope \(\[data-corner="smooth"\], [^{]*\{\s*:scope \{\s*--bark-corner: 0px;\s*--bark-corner-step: 0px;\s*--bark-corner-radius: 0\.375rem;\s*\}/)
  })
})

it('stitches the combobox button in the colour of its border in every state', () => {
  const parts = process.env.BARKUI_SOURCE_PARTS ?? join(import.meta.dirname, '..', 'parts')
  const part = readFileSync(join(parts, 'combobox', 'part.css'), 'utf8')
  const tokens = readFileSync(tokensPath, 'utf8')
  const sheet = pinStates([tokens, LAYERS, css, inPartsLayer(part)].join('\n'))
  const look = cascade(readSheet(sheet))
  const { document } = new JSDOM('').window
  for (const [field, trigger, ink] of [
    ['', '', '--ui-input'],
    ['data-invalid', '', '--bark-danger-text'],
    ['', 'data-invalid', '--bark-danger-text'],
    ['data-disabled', 'data-disabled', '--ui-input'],
    ['data-readonly', 'data-readonly', '--ui-input'],
    ['data-open', 'data-open', '--ui-input'],
  ]) {
    document.body.innerHTML = `<div data-combobox-row>
      <ui-combobox-input><input data-slot="combobox-input" ${field}></ui-combobox-input>
      <ui-combobox-trigger><button data-slot="combobox-trigger" ${trigger}></button></ui-combobox-trigger>
    </div>`
    const button = document.querySelector('button')
    const edge = look.value(button, ink)
    const state = `field ${field || 'at rest'}, button ${trigger || 'at rest'}`
    expect(edge, state).toBeDefined()
    expect(look.value(button, '--bark-corner-edge'), state).toBe(edge)
    expect(look.value(button, 'border'), state).toBe(`1px solid ${edge}`)
    expect(look.value(button, 'background-image'), state).toContain(`linear-gradient(${edge} 0 0)`)
  }

  const forced = cascade(readSheet(sheet, { 'forced-colors': 'active' }))
  for (const invalid of ['', 'data-invalid']) {
    document.body.innerHTML = `<button data-slot="combobox-trigger" data-pin="focus-visible" ${invalid}></button>`
    const button = document.querySelector('button')
    const ring = look.value(button, invalid ? '--bark-danger-text' : '--ui-ring-border')
    expect(look.value(button, 'border-color')).toBe(ring)
    expect(look.value(button, 'background-image')).toContain(`linear-gradient(${ring} 0 0)`)
    expect(look.value(button, 'box-shadow')).toBe('none')
    expect(forced.value(button, 'clip-path')).toBe('none')
    expect(forced.value(button, 'background-image')).toBe('none')
    expect(forced.value(button, 'outline')).toBe('2px solid Highlight')
  }
})

// The focus ring on a knit box (bark-focus) is the box's own edge thickened along the cut: strips placed from the same
// --bark-corner and --bark-corner-step as the clip polygon. Here both are drawn, pixel by pixel, in every corner mode
// and on boxes of more than one size: inside the polygon, the ring's colour must cover exactly the pixels within 2px
// of the cut's edge (so the ring's outside is the cut's silhouette, every step of it), the ground's gap exactly the
// next 2px, and nothing else. A ring drawn as a rectangle, a shadow or an outline, or a strip that no longer follows
// the cut, fails here.
const focusLayer = css.slice(css.indexOf('@layer bark-focus'))
const knitFocus = (() => {
  const at = focusLayer.indexOf('--bark-ring-ink')
  const start = focusLayer.lastIndexOf(':is(', at)
  return focusLayer.slice(start, focusLayer.indexOf('\n  }\n', at))
})()
const forced = focusLayer.slice(focusLayer.indexOf('@media (forced-colors: active)'))
const normal = focusLayer.slice(0, focusLayer.indexOf('@media (forced-colors: active)'))
const list = (prop) => {
  const m = new RegExp(`\\n\\s*${prop}:([^;]*);`).exec(knitFocus)
  if (!m) throw new Error(`no ${prop} in the knit focus rule`)
  return m[1].split(/,(?![^(]*\))/).map((s) => s.trim())
}
const polygon = /clip-path: polygon\(([^;]*)\);/.exec(css)[1].trim().split(/,(?![^(]*\))/).map((p) => p.trim())
const MODES = Object.fromEntries(
  [...css.matchAll(/\[data-corner="(\w+)"\] \{ --bark-corner: (\d+)px; --bark-corner-step: (\d+)px; \}/g)].map((m) => [m[1], [+m[2], +m[3]]]),
)
/** A length from the sheet (px, 100%, the two corner tokens, calc with + - *), at corner c, step s and a side of P. */
const length = (text, c, s, P) => {
  const js = text
    .replaceAll('var(--bark-corner-step)', `(${s})`)
    .replaceAll('var(--bark-corner)', `(${c})`)
    .replaceAll('100%', `(${P})`)
    .replace(/calc\(/g, '(')
    .replace(/(-?\d+(?:\.\d+)?)px/g, '($1)')
  if (!/^[\d\s()+\-*.]+$/.test(js)) throw new Error(`a length the test cannot read: ${text}`)
  return Function(`return ${js}`)()
}
const TERM = /(calc\((?:[^()]|\([^()]*\))*\)|var\([^)]*\)|\S+)/g
const draw = (W, H, c, s) => {
  const pts = polygon.map((p) => {
    const [x, y] = p.match(TERM)
    return [length(x, c, s, W), length(y, c, s, H)]
  })
  const inPoly = (x, y) => {
    let inside = false
    for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
      const [xi, yi] = pts[i]
      const [xj, yj] = pts[j]
      if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside
    }
    return inside
  }
  const images = list('background-image')
  const sizes = list('background-size')
  const rects = list('background-position').map((pos, i) => {
    const [w, h] = sizes[i].match(TERM).map((t, k) => length(t, c, s, k ? H : W))
    const at = Object.fromEntries([...pos.matchAll(/(left|right|top|bottom)\s+(calc\((?:[^()]|\([^()]*\))*\)|\S+)/g)].map((m) => [m[1], m[2]]))
    const x = 'left' in at ? length(at.left, c, s, W) : W - w - length(at.right, c, s, W)
    const y = 'top' in at ? length(at.top, c, s, H) : H - h - length(at.bottom, c, s, H)
    return { x, y, w, h, ink: images[i] }
  })
  const got = []
  const want = []
  // The polygon read once per pixel into a grid; every lookup after that is the grid's.
  const grid = new Uint8Array(W * H)
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) grid[y * W + x] = inPoly(x + 0.5, y + 0.5) ? 1 : 0
  const inside = (x, y) => x >= 0 && y >= 0 && x < W && y < H && grid[y * W + x] === 1
  for (let y = 0; y < H; y++)
    for (let x = 0; x < W; x++) {
      if (!inside(x, y)) continue
      const top = rects.find((r) => x + 0.5 > r.x && x + 0.5 < r.x + r.w && y + 0.5 > r.y && y + 0.5 < r.y + r.h)
      got.push(top ? (top.ink.includes('ring') ? 'R' : 'G') : '.')
      let d = Infinity
      for (let dy = -4; dy <= 4; dy++) for (let dx = -4; dx <= 4; dx++) if (!inside(x + dx, y + dy)) d = Math.min(d, Math.max(Math.abs(dx), Math.abs(dy)))
      want.push(d <= 2 ? 'R' : d <= 4 ? 'G' : '.')
    }
  return { got: got.join(''), want: want.join(''), steps: pts.length }
}

describe('the focus ring on a knit box', () => {
  it('names all four knit corners the test draws', () => {
    expect(Object.keys(MODES).sort()).toEqual(['round', 'soft', 'square', 'stitch'])
  })
  for (const [mode, [c, s]] of Object.entries(MODES))
    for (const [W, H] of [[120, 36], [36, 36], [64, 28], [240, 80]])
      it(`is the cut's own silhouette, 2px of edge then 2px of gap, in ${mode} on a ${W}x${H} box`, () => {
        const { got, want, steps } = draw(W, H, c, s)
        expect(steps).toBe(20)
        expect(got).toBe(want)
        expect(got).toContain('R')
        expect(got).toContain('G')
      })
  it('places its strips from the corner tokens alone, one per side of the polygon in each band, edge over gap', () => {
    const images = list('background-image')
    expect(images.length).toBe(2 * polygon.length)
    expect(images.slice(0, polygon.length).every((i) => i === 'var(--bark-ring-ink)')).toBe(true)
    expect(images.slice(polygon.length).every((i) => i === 'var(--bark-gap-ink)')).toBe(true)
    for (const v of [...list('background-position'), ...list('background-size')].join(' ').matchAll(/var\((--[\w-]+)\)/g))
      expect(['--bark-corner', '--bark-corner-step']).toContain(v[1])
    expect(knitFocus).toMatch(/--bark-ring-edge: var\(--ui-ring-border\);/)
    expect(knitFocus).toMatch(/border-color: var\(--bark-ring-edge\);/)
    expect(knitFocus).toMatch(/\[data-invalid\], \[aria-invalid="true"\]\) \{ --bark-ring-edge: var\(--bark-danger-text\); \}/)
  })
  it('draws no outline, no shadow on a knit box and no halo anywhere outside forced colours', () => {
    expect(knitFocus).toMatch(/box-shadow: none;/)
    for (const m of normal.matchAll(/outline(?:-[\w]+)?:\s*([^;]+);/g)) expect(m[1].trim()).toBe('none')
    expect(normal).not.toMatch(/--ui-ring\)/)
    expect(normal).toMatch(/box-shadow:\s*0 0 0 2px var\(--ui-background\),\s*0 0 0 4px var\(--ui-ring-border\);/)
  })
  it('falls back to a system-colour outline in forced colours, where no clip, gradient or shadow is drawn', () => {
    expect(forced).toMatch(/\[data-slot\]:focus-visible[^{]*\{\s*outline: 2px solid Highlight;/)
    expect(forced).toMatch(/\):focus-visible \{ background-image: none; \}/)
    expect(css).toMatch(/@media \(forced-colors: active\) \{\s*:where\([^)]*\[data-slot="menu-item"\]\s*\) \{ clip-path: none; \}/)
  })
})
