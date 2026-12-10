import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { contrastFromLuminance } from '../../../../design/derive.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { splitList } from '../check/selectors.mjs'
import { contrastDip, flatten, namedRules, readRules, readSchemes, resolveVars, targets, transitionFindings, transitionsOf } from './transition-contrast.mjs'

const css = readRules(readFileSync(new URL('../parts/button/part.css', import.meta.url), 'utf8'))
const base = flatten(readRules(readFileSync(new URL('../css/base.css', import.meta.url), 'utf8')))
const tokens = readFileSync(tokensPath, 'utf8')
const button = css.find(({ prelude }) => prelude === '[data-slot="button"]')
const sheet = readRules(tokens)

const buttonRule = (selector) => button.children.find(({ prelude }) => prelude === selector).declarations
const rest = button.declarations
const ghost = buttonRule('&[data-variant="ghost"]')
const solid = buttonRule('&[data-variant="solid"]')
const destructive = buttonRule('&[data-variant="destructive"]')
const hover = buttonRule('&:hover:not([data-disabled])')
const pressed = buttonRule('&:active:not([data-disabled], [data-pending])')
const disabled = buttonRule('&[data-disabled]')
const disabledGhost = buttonRule('&[data-variant="ghost"][data-disabled]')
// A rule that names more than one variant, as `&[data-variant="solid"], &[data-variant="destructive"]`.
const shared = (variant) =>
  button.children
    .filter(({ prelude }) => splitList(prelude).length > 1 && splitList(prelude).includes(`&[data-variant="${variant}"]`))
    .flatMap(({ declarations }) => declarations)

const tokenRule = (selector) => sheet.find(({ prelude }) => splitList(prelude).includes(selector)).declarations
const SKINS = skinNames(tokens)
const MODES = ['light', 'dark']
const MIN_CONTRAST = 4.5

// Every look a button takes, each with the four states that change its colours. Focus changes neither the label nor
// the fill (held below), so it adds no colour change of its own.
const quiet = [...rest, ...ghost]
const LOOKS = [
  { variant: 'secondary', idle: rest, off: disabled },
  { variant: 'quiet', idle: quiet, off: [...disabled, ...disabledGhost] },
  { variant: 'solid', idle: [...rest, ...shared('solid'), ...solid], off: disabled },
  { variant: 'destructive', idle: [...rest, ...shared('destructive'), ...destructive], off: disabled },
]
const statesOf = ({ idle, off }) => ({
  rest: idle,
  hover: [...idle, ...hover],
  pressed: [...idle, ...hover, ...pressed],
  disabled: [...idle, ...off],
})

const surfaces = SURFACES.map((surface) => ({ surface, vars: tokenRule(`[data-surface="${surface}"]`) }))
const buttonCases = SKINS.flatMap((skin) => {
  const skinVars = tokenRule(`[data-skin="${skin}"]`)
  return surfaces.flatMap(({ surface, vars }) => LOOKS.map((look) => ({
    skin,
    surface,
    variant: look.variant,
    states: Object.entries(statesOf(look)).map(([name, declarations]) => {
      const values = Object.fromEntries([...skinVars, ...vars, ...declarations])
      const rawGround = declarations.findLast(([property]) => targets(property, 'background-color'))?.[1]
      const view = `${skin}/${surface}`
      if (!rawGround) throw new Error(`Cannot read button background in ${view} ${look.variant} ${name}`)
      const ground = resolveVars(rawGround, values)
      const visibleGround = ground === 'transparent' ? values['--ui-background'] : ground
      return {
        name,
        transitions: transitionsOf(declarations, values),
        ...readSchemes(values.color, visibleGround, values, view),
      }
    }),
  })))
})

it('keeps every button variant\'s words at 4.5:1 on every skin and surface in both schemes', () => {
  const failures = []
  let read = 0
  for (const { skin, surface, variant, states } of buttonCases) {
    for (const state of states) {
      for (const mode of MODES) {
        const { ink, ground } = state[mode]
        const ratio = contrastFromLuminance(ink.luminance, ground.luminance)
        read++
        if (ratio < MIN_CONTRAST) failures.push(`${skin}/${mode}/${surface} ${variant} ${state.name}: ${ratio.toFixed(2)}:1`)
      }
    }
  }
  // 4 variants × 4 states × 6 skins × 4 surfaces × 2 schemes. Adding a skin or surface raises the count.
  expect(read).toBeGreaterThanOrEqual(4 * 4 * 6 * 4 * 2)
  expect(failures).toEqual([])
})

it('keeps every button variant\'s words at 4.5:1 at every point of every colour change, between states and between schemes', () => {
  const failures = []
  const counts = { 'state changes': 0, 'scheme changes': 0 }
  for (const { skin, surface, variant, states } of buttonCases) {
    const change = (from, fromMode, to, toMode) => {
      const dip = contrastDip(from[fromMode], to[toMode], to.transitions, MIN_CONTRAST)
      if (dip === undefined) return
      const label = fromMode === toMode ? `${fromMode} ${from.name} → ${to.name}` : `${from.name} ${fromMode} → ${toMode}`
      const detail = typeof dip === 'number' ? `${dip.toFixed(2)}:1` : dip
      failures.push(`${variant} ${skin}/${surface} ${label}: ${detail}`)
    }
    for (const mode of MODES) {
      for (const from of states) {
        for (const to of states) {
          if (from === to) continue
          counts['state changes']++
          change(from, mode, to, mode)
        }
      }
    }
    for (const state of states) {
      counts['scheme changes'] += 2
      change(state, 'light', state, 'dark')
      change(state, 'dark', state, 'light')
    }
  }
  console.log(`button colour changes read: ${counts['state changes']} between states, ${counts['scheme changes']} between schemes`)
  // 4 variants × 6 skins × 4 surfaces × (12 ordered state pairs × 2 schemes, or 4 states × 2 directions).
  expect(counts['state changes']).toBeGreaterThanOrEqual(4 * 6 * 4 * 24)
  expect(counts['scheme changes']).toBeGreaterThanOrEqual(4 * 6 * 4 * 8)
  expect(failures, `${failures.length} button colour changes failed the ${MIN_CONTRAST}:1 check`).toEqual([])
})

it('has no label or fill transition anywhere in the button part CSS or named base rules', () => {
  const partRules = flatten(css)
  const namedBase = namedRules(base, 'button')
  expect(partRules.length).toBeGreaterThanOrEqual(10)
  expect(namedBase.length).toBeGreaterThanOrEqual(4)
  expect([...partRules, ...namedBase].flatMap(transitionFindings)).toEqual([])
})

it('draws the focus ring without moving the button\'s label or fill', () => {
  const focus = [...base, ...flatten(css)].filter(({ prelude }) => /:focus-visible/.test(prelude) && /\[data-slot(="button")?\]/.test(prelude))
  expect(focus.length).toBeGreaterThanOrEqual(2)
  for (const { declarations } of focus) {
    const rule = Object.fromEntries(declarations)
    for (const property of ['color', 'background', 'background-color']) expect(rule).not.toHaveProperty(property)
  }
})

it('switches the secondary and quiet button colours together when the scheme changes', () => {
  const { states } = buttonCases.find(({ skin, surface, variant }) => skin === 'evergreen' && surface === 'base' && variant === 'quiet')
  const { dark, light } = states.find(({ name }) => name === 'rest')
  const previousInkOnNewGround = contrastFromLuminance(dark.ink.luminance, light.ground.luminance).toFixed(2)
  expect(Object.fromEntries(quiet).transition, `Quiet text left in the dark scheme on the light surface reads at ${previousInkOnNewGround}:1`).toBe('none')
  expect(Object.fromEntries(rest).transition, 'Secondary text and fill cross in luminance if both animate between schemes').toBe('none')
})
