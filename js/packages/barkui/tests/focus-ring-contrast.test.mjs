// The focus ring on a knit box (css/base.css, bark-focus) is drawn inside the box: a 2px edge in --bark-ring-edge
// against the page, then a 2px band of the ground, then the box's fill. So the edge must stand 3:1 off every ground
// the box can sit on (WCAG 1.4.11), and it must read apart from the fill it runs round: in the fill's own colour
// it reads as the fill's edge, and only the ground's band shows. Here, for every fill a knit box takes, at rest,
// under the pointer and pressed, in every skin, scheme and surface, the ring base.css draws on it stands 3:1 off the
// fill, or, where the primary stands too close to the ground for any colour to stand 3:1 off both, as far off it
// as any colour can while it keeps 3:1 off every ground (found by scanning luminance, which is all contrast reads).
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { expect, it } from 'vitest'
import { contrastFromLuminance, relativeLuminance } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { splitList } from '../check/selectors.mjs'
import { textBlocks } from '../check/sheet-text.mjs'

// Every rule of a sheet with its own declarations and the selector of the rule it is nested in.
function readRules(css) {
  const out = []
  const walk = (blocks, parent) => {
    for (const { prelude, declarations, blocks: inner } of blocks) {
      out.push({
        prelude,
        parent,
        declarations: Object.fromEntries(declarations.flatMap((text) => {
          const m = /^\s*([-\w]+)\s*:\s*([^]*)$/.exec(text.replace(/\/\*[^]*?\*\//g, ''))
          return m ? [[m[1], m[2].trim()]] : []
        })),
      })
      walk(inner, prelude)
    }
  }
  walk(textBlocks(css, { ownDeclarations: true }), '')
  return out
}

const parts = process.env.BARKUI_SOURCE_PARTS ?? fileURLToPath(new URL('../parts/', import.meta.url))
const partRules = (name) => {
  const file = join(parts, name, 'part.css')
  return existsSync(file) ? readRules(readFileSync(file, 'utf8')) : []
}
const nested = (rules, top, selector) => {
  const parent = rules.find((r) => splitList(r.prelude).includes(top))
  return parent && rules.find((r) => r.parent === parent.prelude && r.prelude === selector)?.declarations
}

// The knit focus rule and what it sets --bark-ring-edge to, on a box and in each rule nested in it.
const base = readRules(readFileSync(new URL('../css/base.css', import.meta.url), 'utf8'))
const knitFocus = base.find((r) => r.declarations['--bark-ring-ink'])
const ringOn = (box) => {
  const own = base.filter((r) => r.parent === knitFocus.prelude && splitList(r.prelude).includes(`&${box}`))
  return own.at(-1)?.declarations['--bark-ring-edge'] ?? knitFocus.declarations['--bark-ring-edge']
}

// Every fill a knit box takes, with the box base.css matches it as. The solid button's and the toggle's fills are
// read from their parts; the rest are the sheet's state fills each part names in its own comment.
const button = partRules('button')
const solid = nested(button, '[data-slot="button"]', '&[data-variant="solid"]') ?? {}
const toggleOn = nested(partRules('toggle'), '[data-slot="toggle"]:not([data-slot="toolbar"] *)', '&[data-pressed]') ?? {}
const LOOKS = [
  { look: 'solid button', box: '[data-slot="button"][data-variant="solid"]', fills: [solid['--bark-button-bg'], solid['--bark-button-hover-bg'], solid['--bark-button-press-bg']] },
  { look: 'toggle, on', box: '[data-slot="toggle"][data-pressed]:not([data-disabled])', fills: [toggleOn['--bark-toggle-bg'] ?? 'var(--ui-primary)', toggleOn['--bark-toggle-hover-bg'] ?? 'var(--ui-primary-hover)', toggleOn['--bark-toggle-press-bg'] ?? 'var(--ui-primary-pressed)'] },
  { look: 'secondary and quiet button, toggle off, text box, bar control', box: '[data-slot="button"]', fills: ['var(--ui-background)', 'var(--ui-muted-hover)', 'var(--ui-muted-pressed)'] },
  { look: 'destructive button', box: '[data-slot="button"][data-variant="destructive"]', fills: ['var(--bark-danger-soft)', 'var(--bark-danger-soft-hover)', 'var(--bark-danger-soft-pressed)'] },
  { look: 'disabled box, read-only field', box: '[data-slot="button"][data-disabled]', fills: ['var(--ui-muted)'] },
  { look: 'highlighted and selected item', box: '[data-slot="menu-item"]', fills: ['var(--bark-highlight)', 'var(--bark-selected)'] },
].map((l) => ({ ...l, ring: ringOn(l.box) }))

const sheetText = readFileSync(tokensPath, 'utf8')
const tokens = readRules(sheetText)
const tokenRule = (selector) => tokens.find((r) => splitList(r.prelude).includes(selector)).declarations
const SKINS = skinNames(sheetText)
const DEPTHS = ['m2', 'm1', '1', '2', '3']
const luminance = new Map()
const lum = (hsl) => luminance.get(hsl) ?? luminance.set(hsl, relativeLuminance(...paint(hsl))).get(hsl)
const ratio = (a, b) => contrastFromLuminance(a, b)

function resolver(vars, at) {
  return function resolve(value) {
    const ref = /^var\((--[\w-]+)\)$/.exec(value ?? '')
    if (ref) return resolve(vars[ref[1]])
    const pair = /^light-dark\((hsl\([^)]*\)), (hsl\([^)]*\))\)$/.exec(value ?? '')
    if (!pair) throw new Error(`Cannot read ${value} in ${at}`)
    return [pair[1], pair[2]]
  }
}

// The most any colour stands off every fill in `fills` while it keeps 3:1 off every ground in `grounds`.
function reachable(grounds, fills) {
  let best = 0
  for (let i = 0; i <= 2000; i++) {
    const x = i / 2000
    if (Math.min(...grounds.map((g) => ratio(x, g))) < 3) continue
    best = Math.max(best, Math.min(...fills.map((f) => ratio(x, f))))
  }
  return best
}

it('draws the focus ring on every knit fill 3:1 off every ground and as far off the fill as any colour can, to 3:1, in every skin, scheme and surface', () => {
  const failures = []
  let read = 0
  for (const skin of SKINS) for (const { look, ring, fills } of LOOKS) {
    // A ring value is shared by every surface and scheme that writes the same colour for it (base, raised and sunken
    // in one scheme, with inverse in the other), and it must hold on all of them at once, so that is what can be reached.
    const cases = SURFACES.flatMap((surface) => {
      const resolve = resolver({ ...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`) }, `${skin}/${surface}`)
      const ringPair = resolve(ring), groundPairs = ['var(--ui-background)', ...DEPTHS.map((k) => `var(--bark-${surface}-depth-${k})`)].map(resolve), fillPairs = fills.map(resolve)
      return [0, 1].map((i) => ({ at: `${skin}/${['light', 'dark'][i]}/${surface} ${look}`, ring: ringPair[i], grounds: groundPairs.map((p) => lum(p[i])), fills: fillPairs.map((p) => lum(p[i])) }))
    })
    const groups = Map.groupBy(cases, (c) => c.ring)
    for (const group of groups.values()) {
      const floor = Math.min(3, reachable(group.flatMap((c) => c.grounds), group.flatMap((c) => c.fills))) - 0.05
      for (const { at, ring: r, grounds, fills: f } of group) {
        read++
        const onGround = Math.min(...grounds.map((g) => ratio(lum(r), g)))
        const offFill = Math.min(...f.map((x) => ratio(lum(r), x)))
        if (onGround < 3) failures.push(`${at}: ring ${onGround.toFixed(2)}:1 off the ground, under 3`)
        if (offFill < floor) failures.push(`${at}: ring ${offFill.toFixed(2)}:1 off the fill, under ${(floor + 0.05).toFixed(2)} (3, or the most any colour reaches here)`)
      }
    }
  }
  // 6 looks × 6 skins × 4 surfaces × 2 schemes. Adding a skin, surface or look raises the count.
  expect(read).toBeGreaterThanOrEqual(6 * 6 * 4 * 2)
  expect(failures).toEqual([])
})

it('gives the solid button and a toggle that is on a ring of their own, not the edge every other box takes', () => {
  expect(ringOn('[data-slot="button"][data-variant="solid"]')).toBe('var(--bark-primary-ring)')
  expect(ringOn('[data-slot="toggle"][data-pressed]:not([data-disabled])')).toBe('var(--bark-primary-ring)')
  expect(ringOn('[data-slot="button"]')).toBe('var(--ui-ring-border)')
})
