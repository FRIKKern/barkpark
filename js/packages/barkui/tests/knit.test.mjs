// The knit corner (docs/decisions/0009-knit-corner.md, 0011-drawn-corner.md): base.css names the knit boxes in each rule
// that cuts or draws them, rings them, lifts the cut in forced colours or takes the corner off (the smooth corner). A box in
// one list and not another would be cut with no ring, or stay knit on a smooth page.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { describe, expect, it } from 'vitest'
import { inPartsLayer } from '../build/css-lint.mjs'
import { LAYERS } from '../build/dist.mjs'
import { pinStates, tokensPath } from '../build/showroom.mjs'
import { PRESS_LISTS } from '../check/motion.mjs'
import { installHelpers } from '../check/probes.mjs'
import { readWebCss } from '../sdk/assets.mjs'
import { cascade, readSheet, splitTop } from './dist-cascade.mjs'

const css = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const lists = [...css.matchAll(/:(?:where|is)\(\s*((?:\[data-slot="[^"]+"\][^,)]*,\s*)+\[data-slot="[^"]+"\][^,)]*?)\s*\)/g)].map((m) =>
  m[1].split(',').map((s) => s.trim()).sort(),
)

describe('the knit boxes in css/base.css', () => {
  it('are one list in the cut, the forced-colours lift, the ring and its forced-colours rule, one in the drawing and its ring, and both in the smooth corner', () => {
    expect(lists.length).toBe(7)
    const [cut, lift, drawn, cutRing, drawnRing, forcedRing, smooth] = lists
    for (const list of [lift, cutRing, forcedRing]) expect(list).toEqual(cut)
    expect(drawn).toEqual(['[data-slot="button"]', '[data-slot="input"]', '[data-slot="menu-item"]'])
    expect(drawnRing).toEqual(drawn)
    expect(smooth).toEqual([...cut, ...drawn].sort())
    expect(new Set(smooth).size).toBe(16)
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

// The focus ring on a knit box that is cut (bark-focus) is the box's own edge thickened along the cut: strips placed from the same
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

describe('the focus ring on a knit box that is cut', () => {
  it('names all four knit corners the test draws', () => {
    expect(Object.keys(MODES).sort()).toEqual(['round', 'soft', 'square', 'stitch'])
  })
  for (const [mode, [c, s]] of Object.entries(MODES))
    for (const [W, H] of [[120, 36], [64, 28], [240, 80]])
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
    expect(css).toMatch(/@media \(forced-colors: active\) \{\s*:where\([^)]*\[data-slot="menu-trigger"\]\s*\) \{ clip-path: none; \}/)
  })
})

// A drawn box, read by the browser check's own reader (check/probes.mjs drawsKnit, knitFault and ring), with the sheet's
// values worked out as a browser computes them (dist-cascade.mjs). So this holds the drawing, and it holds the reader:
// each fault planted below must turn it red.
const base = css
const partCss = ['button', 'text-field', 'menu'].map((n) => readFileSync(join(import.meta.dirname, '..', 'parts', n, 'part.css'), 'utf8'))
const LOADED = {
  whole: (own) => [readFileSync(tokensPath, 'utf8'), LAYERS, readWebCss(), base, ...partCss.map((p) => inPartsLayer(p)), own].join('\n'),
  'part by part': (own) => [readWebCss(), readFileSync(tokensPath, 'utf8'), base, ...partCss, own].join('\n'),
}
const worked = new Map()
const lookOf = (loaded, own = '') => {
  const key = `${loaded} ${own}`
  if (!worked.has(key)) worked.set(key, cascade(readSheet(pinStates(LOADED[loaded](own)))))
  return worked.get(key)
}
/** calc() worked out along a side, as a browser writes it: 4px, 100%, calc(100% - 8px). */
const lengths = (text) => {
  const terms = text.match(TERM).map((t) => {
    if (!/\d/.test(t)) return t
    const [none, all] = [0, 1000].map((P) => length(t, 0, 0, P))
    const [part, px] = [(all - none) / 10, none]
    return part ? (px ? `calc(${part}% ${px < 0 ? '-' : '+'} ${Math.abs(px)}px)` : `${part}%`) : `${px}px`
  })
  return terms.join(' ')
}
const rgbOf = (text) => {
  const m = /^hsla?\(([\d.]+)[ ,]+([\d.]+)%[ ,]+([\d.]+)%(?: \/ ([\d.]+))?\)$/.exec(text)
  if (m) {
    const [h, s, l] = [Number(m[1]), m[2] / 100, m[3] / 100]
    const at = (n) => { const k = (n + h / 30) % 12; return Math.round(255 * (l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1)))) }
    return [at(0), at(8), at(4), Number(m[4] ?? 1)]
  }
  const rgb = /^rgba?\(([^)]*)\)$/.exec(text)?.[1].split(',').map(Number)
  if (!rgb) throw new Error(`a colour the test cannot read: ${text}`)
  return [...rgb.slice(0, 3), rgb[3] ?? 1]
}
const plainly = (text) => text
  .replace(/\btransparent\b|#0000\b/g, 'rgba(0, 0, 0, 0)')
  .replace(/#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})\b/gi, (_, ...hex) => `rgb(${hex.slice(0, 3).map((n) => parseInt(n, 16)).join(', ')})`)
  .replace(/hsla?\([^()]*\)/g, (c) => { const [r, g, b, a] = rgbOf(c); return a === 1 ? `rgb(${r}, ${g}, ${b})` : `rgba(${r}, ${g}, ${b}, ${a})` })
const FIRST = { 'background-image': 'none', 'background-color': 'transparent', 'border-color': 'transparent', 'border-style': 'none', 'border-width': '0px', 'border-radius': '0px', 'clip-path': 'none', 'mask-image': 'none', 'outline-style': 'none', 'outline-width': '0px', 'box-shadow': 'none' }
const SHORT = { 'background-color': ['background', 0], 'border-width': ['border', 0], 'border-style': ['border', 1], 'border-color': ['border', 2] }

// One window for every box: a window for each takes gigabytes. `now` is the box in it, and what it is read by.
const { window: w } = new JSDOM('<!doctype html><html><body></body></html>', { runScripts: 'outside-only' })
let now
/** A property as the browser computes it, from the sheet `now` is read by. */
function computed(el, prop) {
  const { look, it: box, W, H } = now
  // The reader's own colour probe: what is set on it is what it computes.
  if (el.localName === 'span') return prop === 'color' ? plainly(el.style.color) : ''
  if (prop.startsWith('--')) return look.colour(el, prop) ?? ''
  if (el === box && prop === 'width') return `${W}px`
  if (el === box && prop === 'height') return `${H}px`
  if (el === w.document.body && prop === 'background-color') return plainly(look.colour(el, '--ui-background'))
  if (prop === 'border-image-source') return plainly((look.colour(el, 'border-image') ?? 'none').replace(/ 1$/, ''))
  const all = prop.replace(/^(border)-(?:top|right|bottom|left)-(color|width|style)$/, '$1-$2').replace(/^border-.*-radius$/, 'border-radius').replace(/^overflow-[xy]$/, 'overflow')
  const [short, nth] = SHORT[all] ?? []
  const said = look.colour(el, all) ?? (short && look.colour(el, short) && splitTop(look.colour(el, short), ' ')[nth]) ?? FIRST[all] ?? ''
  const v = plainly(said)
  if (v && /^background-(position|size)$/.test(prop)) return splitTop(v).map(lengths).join(', ')
  // A browser writes a shadow's colour first, then all four of its lengths.
  if (prop === 'box-shadow' && v !== 'none') return splitTop(v).map((shadow) => { const [, at, ink] = /^(.*?)\s*(rgba?\([^)]*\))$/.exec(shadow); return `${ink} ${lengths(at)}` }).join(', ')
  return v
}
w.getComputedStyle = (el) => new Proxy({}, { get: (_, name) => (name === 'getPropertyValue' ? (prop) => computed(el, prop) : computed(el, String(name).replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`))) })
const create = w.document.createElement.bind(w.document)
w.document.createElement = (tag) => {
  const el = create(tag)
  if (tag === 'span') Object.defineProperty(el, 'style', { value: { setProperty() {} } })
  return el
}
w.HTMLCanvasElement.prototype.getContext = () => ({ clearRect() {}, fillRect() {}, getImageData() { const [r, g, b, a] = rgbOf(this.fillStyle); return { data: [r, g, b, a * 255] } } })
// jsdom has no top layer.
const { matches } = w.Element.prototype
w.Element.prototype.matches = function (s) { return /:popover-open/.test(s) ? false : matches.call(this, s) }
w.eval(`(${installHelpers})(${JSON.stringify(PRESS_LISTS)})`)
const h = w.__barkCheck

/** Puts one box in the window, W by H with `room` round it inside #round, and gives it back. */
function boxOf(body, { html = '', loaded = 'whole', own = '', W = 71, H = 36, room = 100 } = {}) {
  const root = w.document.documentElement
  for (const { name } of [...root.attributes]) root.removeAttribute(name)
  for (const [, name, value] of html.matchAll(/([\w-]+)="([^"]*)"/g)) root.setAttribute(name, value)
  w.document.body.innerHTML = `<div id="round">${body}</div>`
  const [it, round] = ['it', 'round'].map((id) => w.document.getElementById(id))
  const rect = (out) => ({ left: -out, top: -out, right: W + out, bottom: H + out, width: W + 2 * out, height: H + 2 * out })
  it.getBoundingClientRect = () => rect(0)
  round.getBoundingClientRect = () => rect(room)
  Object.defineProperties(round, { clientWidth: { value: W + 2 * room }, clientHeight: { value: H + 2 * room } })
  // A cascade keeps what it worked out for an element, and these are new ones each time.
  now = { look: lookOf(loaded, own), it, W, H }
  return it
}
const CORNERS = ['', ...Object.keys(MODES).map((m) => `data-corner="${m}"`)]
const FOCUS = 'data-pin="focus-visible"'
const button = (more = '') => `<button id="it" data-slot="button" ${more}>Save</button>`
const field = (more = '') => `<input id="it" data-slot="input" ${more}>`
const row = (more = '') => `<div id="it" data-slot="menu-item" ${more}>Rename</div>`
const DRAWN = {
  button: button(), 'under the hand': button('data-pin="hover"'), pressed: button('data-pin="hover active"'), 'main action': button('data-variant="solid"'), quiet: button('data-variant="ghost"'),
  destructive: button('data-variant="destructive"'), off: button('data-disabled'), field: field(), 'search field': field('type="search"'), 'field, wrong': field('data-invalid'), 'field, off': field('data-disabled'),
  'field, read only': field('data-readonly'), row: row(), 'row, lit': row('data-highlighted'), 'row, off': row('data-disabled'),
}

describe('a knit box that is drawn', () => {
  for (const loaded of Object.keys(LOADED)) for (const corner of CORNERS)
    it(`has a whole line, an even fill and nothing in its corners, at rest and in focus, loaded ${loaded}, ${corner || 'as it comes'}`, () => {
      for (const scheme of ['data-color-scheme="light"', 'data-color-scheme="dark"', 'data-color-scheme="light" dir="rtl"']) for (const [name, body] of Object.entries(DRAWN)) for (const pin of ['', FOCUS]) {
        const el = boxOf(body.replace(' data-slot', ` ${pin} data-slot`).replace(/data-pin="focus-visible"(.*)data-pin="([\w ]+)"/, 'data-pin="$2 focus-visible"$1'), { html: `${corner} ${scheme}`, loaded, W: name.includes('field') ? 190 : 71 })
        const where = `${scheme}, ${name}, ${pin}`
        expect(h.drawsKnit(el), where).toBe(true)
        expect(h.knitFault(el), where).toBe(null)
        const ring = h.ring(el)
        if (pin) expect(ring, where).toEqual({ ratio: expect.any(Number) })
        else expect(ring.fail, where).toMatch(/^no ring in the knit box's own steps/)
      }
    }, 60_000)
  it('is not read as drawn where a smooth corner, the quiet profile or a look takes its corner off, and is again in a nearer one', () => {
    for (const html of ['data-corner="smooth"', 'data-profile="quiet"', 'data-look="clean"', 'data-look="retro"', 'data-look="retro" data-corner="soft"']) expect(h.drawsKnit(boxOf(button(), { html })), html).toBe(false)
    for (const html of ['data-corner="smooth"', 'data-profile="quiet"', 'data-look="clean"']) {
      const el = boxOf(`<div data-corner="round">${button(FOCUS)}</div>`, { html })
      expect([h.drawsKnit(el), h.knitFault(el), h.ring(el).fail], html).toEqual([true, null, undefined])
    }
  })
  const say = (own, more = {}) => h.ring(boxOf(button(FOCUS), { own, ...more })).fail
  it('is red with no ring, with a ring that is a plain rectangle, one side short, or in another colour, and with a second one', () => {
    const keys = '[data-slot="button"]:focus-visible'
    expect(say('')).toBeUndefined()
    expect(say(`${keys} { box-shadow: none; }`)).toMatch(/^no ring/)
    expect(say(`${keys} { box-shadow: 0 0 0 2px var(--ui-background), 0 0 0 4px var(--ui-ring-border); }`)).toMatch(/is not whole|does not follow the step/)
    expect(say(`${keys} { --bark-ring-back: 0px; }`)).toMatch(/is not whole/)
    expect(say(`${keys} { --bark-ring-edge: var(--ui-input); }`)).toMatch(/is not whole/)
    expect(say(`${keys} { outline: 2px solid var(--ui-ring-border); outline-style: solid; outline-width: 2px; }`)).toMatch(/^a second ring/)
  })
  it('is red with a ring that is cut: by the box itself, or by what is round it and leaves it less than 4px', () => {
    expect(say('[data-slot="button"] { clip-path: inset(0px); }')).toMatch(/is cut by a clip-path/)
    expect(say('#round { overflow: hidden; }', { room: 0 })).toMatch(/cut off by div#round/)
    expect(say('#round { overflow: hidden; }', { room: 3 })).toMatch(/cut off by div#round/)
    expect(say('#round { overflow: auto; }', { room: 4 })).toBeUndefined()
  })
  it('is red with any one strip of its line taken away', () => {
    for (const corner of ['soft', 'round']) {
      const html = `data-corner="${corner}"`
      const sizes = splitTop(lookOf('whole').value(boxOf(button(), { html }), 'background-size'))
      expect(sizes.length).toBe(29)
      for (let i = 3; i < 23; i++) {
        const planted = boxOf(button(), { html, own: `[data-slot="button"] { background-size: ${sizes.with(i, '0px 0px').join(', ')}; }` })
        expect(h.knitFault(planted), `${corner}, strip ${i - 2}`).toMatch(/^has a gap in its line/)
      }
    }
  }, 60_000)
  it('is red with a corner that is painted, by its border or by its fill, and with a step that is missing', () => {
    const fault = (own) => h.knitFault(boxOf(button(), { own }))
    expect(fault('')).toBe(null)
    expect(fault('[data-slot="button"] { border-image: none; }')).toMatch(/^paints its corner/)
    expect(fault('[data-slot="button"] { background-clip: border-box; }')).toMatch(/^paints its corner/)
    expect(fault('[data-slot="button"] { --bark-corner-step: 4px; }')).toMatch(/^has no knit step/)
    expect(fault('[data-slot="button"] { --bark-corner: 0px; --bark-corner-step: 0px; }')).toMatch(/^has no knit step/)
    expect(fault('[data-slot="button"] { border-radius: 6px; }')).toMatch(/^is rounded/)
  })
  it('is the plain box with the system\'s outline in forced colours', () => {
    const look = cascade(readSheet(pinStates(LOADED.whole('')), { 'forced-colors': 'active' }))
    for (const [name, body] of Object.entries({ button: button(FOCUS), field: field(FOCUS), row: row(FOCUS) })) {
      const el = boxOf(body)
      expect(['background-image', 'background-clip', 'border-image', 'clip-path'].map((p) => look.value(el, p) ?? 'none'), name).toEqual(['none', 'none', 'none', 'none'])
      expect([look.value(el, 'outline'), look.value(el, 'outline-offset'), look.value(el, 'border-radius')], name).toEqual(['2px solid Highlight', '2px', '0'])
    }
  })
  it('draws with what part.css may not set, and no part sets it', () => {
    for (const p of partCss) expect(p.replace(/\/\*[^]*?\*\//g, '')).not.toMatch(/background-clip|border-image/)
  })
})
