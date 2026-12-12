import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { expect, it } from 'vitest'
import { contrastFromLuminance } from '../../../../design/derive.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { splitList } from '../check/selectors.mjs'
import { contrastDip, flatten, namedRules, readRules, readSchemes, targets, transitionFindings, transitionsOf } from './transition-contrast.mjs'

const tokens = readFileSync(tokensPath, 'utf8')
const sheet = readRules(tokens)
const base = flatten(readRules(readFileSync(new URL('../css/base.css', import.meta.url), 'utf8')))
const parts = process.env.BARKUI_SOURCE_PARTS ?? fileURLToPath(new URL('../parts/', import.meta.url))
const MODES = ['light', 'dark']
// The toggle's eye and the stepper's plus and minus are icons in currentColor.
const MIN_CONTRAST = 3

const tokenRule = (selector) => sheet.find(({ prelude }) => splitList(prelude).includes(selector)).declarations
const views = skinNames(tokens).flatMap((skin) => SURFACES.map((surface) => ({
  view: `${skin}/${surface}`,
  vars: Object.fromEntries([...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`)]),
})))

const HOVER = '&:hover:not([data-disabled])'
const DISABLED = '&[data-disabled]'
const PARTS = [
  {
    name: 'password-input', slots: ['password-input-toggle'], minRules: 10, minBaseRules: 4,
    // Focus only draws the ring. Showing the password changes the eye's shape with the same currentColor.
    states: { rest: [], hover: [HOVER], pressed: [HOVER, '&:active:not([data-disabled])'], disabled: [DISABLED] },
  },
  {
    name: 'number-input', slots: ['number-input-decrement', 'number-input-increment'], minRules: 10,
    // The stepper has no separate pressed or focused look. At-bound also uses data-disabled.
    states: { rest: [], hover: [HOVER], disabled: [DISABLED], readonly: [DISABLED, '&[data-readonly]'] },
  },
]

function looksFor(sheet, slot, states) {
  const rules = sheet.filter(({ prelude }) => splitList(prelude).includes(`[data-slot="${slot}"]`))
  expect(rules.length, slot).toBeGreaterThanOrEqual(1)
  return Object.entries(states).map(([name, selectors]) => {
    const nested = rules.flatMap(({ children }) => children)
    for (const selector of selectors) expect(nested.some(({ prelude }) => prelude === selector), selector).toBe(true)
    const declarations = rules.flatMap((rule) => [
      ...rule.declarations,
      ...rule.children.filter(({ prelude }) => selectors.includes(prelude)).flatMap(({ declarations }) => declarations),
    ])
    return { name, declarations }
  })
}

for (const { name, slots, minRules, minBaseRules, states } of PARTS) {
  const sheet = readRules(readFileSync(join(parts, name, 'part.css'), 'utf8'))

  it(`${name} keeps its icons at 3:1 through state and scheme changes`, () => {
    const counts = { settled: 0, state: 0, scheme: 0 }
    const failures = { settled: [], state: [], scheme: [] }
    const record = (kind, label, ratio) => {
      counts[kind]++
      if (ratio !== undefined) failures[kind].push(`${label}: ${typeof ratio === 'number' ? `${ratio.toFixed(2)}:1` : ratio}`)
    }
    for (const slot of slots) {
      const looks = looksFor(sheet, slot, states)
      for (const { view, vars } of views) {
        const samples = looks.map(({ name, declarations }) => {
          const values = { ...vars, ...Object.fromEntries(declarations) }
          const ground = declarations.findLast(([property]) => targets(property, 'background-color'))?.[1]
          expect(values.color, slot).toBeDefined()
          expect(ground, slot).toBeDefined()
          return { name, transitions: transitionsOf(declarations, values), ...readSchemes(values.color, ground, values, view) }
        })
        const label = `${slot} ${view}`
        for (const from of samples) {
          for (const mode of MODES) {
            const { ink, ground } = from[mode]
            const ratio = contrastFromLuminance(ink.luminance, ground.luminance)
            record('settled', `${label} ${mode} ${from.name}`, ratio < MIN_CONTRAST ? ratio : undefined)
            for (const to of samples.filter((to) => to !== from)) {
              record('state', `${label} ${mode} ${from.name} → ${to.name}`, contrastDip(from[mode], to[mode], to.transitions, MIN_CONTRAST))
            }
            const other = mode === 'light' ? 'dark' : 'light'
            record('scheme', `${label} ${from.name} ${mode} → ${other}`, contrastDip(from[mode], from[other], from.transitions, MIN_CONTRAST))
          }
        }
      }
    }
    // Per slot: six skins, four surfaces, four states and two schemes.
    const minimum = slots.length * 6 * 4 * 4 * 2
    expect(counts.settled).toBeGreaterThanOrEqual(minimum)
    expect(counts.state).toBeGreaterThanOrEqual(minimum * 3)
    expect(counts.scheme).toBeGreaterThanOrEqual(minimum)
    const summary = Object.keys(counts).map((kind) => {
      const dips = failures[kind]
      return `${kind}: ${dips.length}/${counts[kind]} failed${dips.length ? ` (e.g. ${dips[0]})` : ''}`
    }).join('\n')
    expect(Object.values(failures).flat().length, summary).toBe(0)
  })

  it(`${name} has no icon or fill transition anywhere in its part CSS or named base rules`, () => {
    const partRules = flatten(sheet)
    expect(partRules.length).toBeGreaterThanOrEqual(minRules)
    expect(base.length).toBeGreaterThanOrEqual(20)
    const namedBase = namedRules(base, name)
    // The password input has named base rules. The number input currently has none.
    if (minBaseRules !== undefined) expect(namedBase.length).toBeGreaterThanOrEqual(minBaseRules)
    expect([...partRules, ...namedBase].flatMap(transitionFindings)).toEqual([])
  })
}
