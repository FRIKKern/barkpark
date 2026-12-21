// A toggle that is on shows it by its fill (WCAG 1.4.11): the fill stands 3:1 or more off the ground, and its words
// read at 4.5:1 on it, at rest, under the pointer and pressed, in every skin, scheme and surface. An edge alone that
// darkens when the toggle turns on is not enough; the fill is what a person reads as "on". Read for each toggle
// BarkUI draws: alone (parts/toggle) and in a toolbar (parts/toolbar). Where no BarkUI part draws a toggle alone, UI
// SDK's own sheet does, and that is what an app gets and what is read.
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
import { webCssPath } from '../sdk/assets.mjs'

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
  return existsSync(file) ? readRules(readFileSync(file, 'utf8')) : null
}
// A rule by its selector (one arm of its list), and, under it, a nested rule by its own selector text.
const rule = (rules, selector, nested) => {
  const top = rules.find((r) => splitList(r.prelude).includes(selector))
  if (!nested) return top?.declarations
  return top && rules.find((r) => r.parent === top.prelude && r.prelude === nested)?.declarations
}
const merge = (...layers) => Object.assign({}, ...layers.filter(Boolean))

const LOOKS = []
const alone = partRules('toggle')
if (alone) {
  const top = '[data-slot="toggle"]:not([data-slot="toolbar"] *)'
  const on = merge(rule(alone, top), rule(alone, top, '&[data-pressed]'))
  const hover = merge(on, rule(alone, top, '&:hover:not([data-disabled])'))
  LOOKS.push({ toggle: 'alone (parts/toggle)', states: { rest: on, hover, pressed: merge(hover, rule(alone, top, '&:active:not([data-disabled])')) } })
} else {
  // UI SDK's sheet: its button group rule, the pressed toggle's fill over it, and the group's hover over that.
  const sdk = readRules(readFileSync(webCssPath(), 'utf8'))
  const group = sdk.find((r) => r.prelude.startsWith(':is(') && r.prelude.includes('[data-slot="toggle"]') && r.prelude.includes('[data-slot="button"]'))
  const on = merge(group.declarations, rule(sdk, '[data-slot="toggle"][data-pressed]'))
  const hover = merge(on, sdk.find((r) => r.parent === group.prelude && r.prelude === '&:hover:not([data-disabled])')?.declarations)
  LOOKS.push({ toggle: "alone (UI SDK's sheet: no BarkUI part)", states: { rest: on, hover, pressed: hover } })
}
const toolbar = partRules('toolbar')
{
  const top = '[data-slot="toolbar"] [data-slot="toggle"]'
  const pressedTop = rule(toolbar, `${top}[data-pressed]`)
  const onTop = `${top}[data-pressed]:not([data-disabled])`
  const rest = merge(rule(toolbar, top), pressedTop, rule(toolbar, onTop))
  const hover = merge(rule(toolbar, top), pressedTop, rule(toolbar, top, '&:hover:not([data-disabled])'), rule(toolbar, onTop), rule(toolbar, onTop, '&:hover'))
  const pressed = merge(hover, rule(toolbar, top, '&:active:not([data-disabled])'), rule(toolbar, onTop), rule(toolbar, onTop, '&:hover'), rule(toolbar, onTop, '&:active'))
  LOOKS.push({ toggle: 'in a toolbar (parts/toolbar)', states: { rest, hover, pressed } })
}

const tokens = readRules(readFileSync(tokensPath, 'utf8'))
const tokenRule = (selector) => tokens.find((r) => splitList(r.prelude).includes(selector)).declarations
const SKINS = skinNames(readFileSync(tokensPath, 'utf8'))
const luminance = new Map()
const lum = (hsl) => luminance.get(hsl) ?? luminance.set(hsl, relativeLuminance(...paint(hsl))).get(hsl)

function colours(vars, at) {
  function resolve(value) {
    if (value === 'transparent') return resolve(vars['--ui-background'])
    const ref = /^var\((--[\w-]+)\)$/.exec(value)
    if (ref) return resolve(vars[ref[1]])
    const pair = /^light-dark\((hsl\([^)]*\)), (hsl\([^)]*\))\)$/.exec(value ?? '')
    if (!pair) throw new Error(`Cannot read ${value} in ${at}`)
    return [pair[1], pair[2]]
  }
  return {
    ground: resolve(vars['--ui-background']),
    fill: resolve(vars['background-color'] ?? vars.background),
    words: resolve(vars.color),
  }
}

it("keeps a toggle that is on 3:1 off its ground by its fill, with its words at 4.5:1 on it, in every skin, scheme and surface", () => {
  const failures = []
  let read = 0
  for (const skin of SKINS) for (const surface of SURFACES) for (const { toggle, states } of LOOKS) for (const [state, props] of Object.entries(states)) {
    const at = `${skin}/${surface} ${toggle} on, ${state}`
    const { ground, fill, words } = colours({ ...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`), ...props }, at)
    for (const [i, mode] of ['light', 'dark'].entries()) {
      const fillOff = contrastFromLuminance(lum(fill[i]), lum(ground[i]))
      const wordsOn = contrastFromLuminance(lum(words[i]), lum(fill[i]))
      read++
      if (fillOff < 3) failures.push(`${skin}/${mode}/${surface} ${toggle} on, ${state}: fill ${fillOff.toFixed(2)}:1 off the ground, under 3`)
      if (wordsOn < 4.5) failures.push(`${skin}/${mode}/${surface} ${toggle} on, ${state}: words ${wordsOn.toFixed(2)}:1 on the fill, under 4.5`)
    }
  }
  // 2 toggles × 3 states × 6 skins × 4 surfaces × 2 schemes. Adding a skin or surface raises the count.
  expect(read).toBeGreaterThanOrEqual(2 * 3 * 6 * 4 * 2)
  expect(failures).toEqual([])
})
