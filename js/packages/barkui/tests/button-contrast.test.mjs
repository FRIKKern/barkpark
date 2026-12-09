import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { contrastFromLuminance, relativeLuminance } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { textBlocks } from '../check/sheet-text.mjs'
import { splitList } from '../check/selectors.mjs'

const css = readFileSync(new URL('../parts/button/part.css', import.meta.url), 'utf8')
const base = readFileSync(new URL('../css/base.css', import.meta.url), 'utf8')
const tokens = readFileSync(tokensPath, 'utf8')
const button = textBlocks(css).find(({ prelude }) => prelude === '[data-slot="button"]')
const sheet = textBlocks(tokens)

function declarations({ body }) {
  const own = body.replace(/\/\*[^]*?\*\//g, '').split('{', 1)[0]
  return Object.fromEntries([...own.matchAll(/^\s*([\w-]+):\s*([^;]+);/gm)].map(([, name, value]) => [name, value.trim()]))
}

const buttonRule = (selector) => declarations(button.blocks.find(({ prelude }) => prelude === selector))
const rest = declarations(button)
const ghost = buttonRule('&[data-variant="ghost"]')
const solid = buttonRule('&[data-variant="solid"]')
const destructive = buttonRule('&[data-variant="destructive"]')
const hover = buttonRule('&:hover:not([data-disabled])')
const pressed = buttonRule('&:active:not([data-disabled], [data-pending])')
const disabled = buttonRule('&[data-disabled]')
const disabledGhost = buttonRule('&[data-variant="ghost"][data-disabled]')
// A rule that names more than one variant, as `&[data-variant="solid"], &[data-variant="destructive"]`.
const shared = (variant) =>
  Object.assign({}, ...button.blocks.filter(({ prelude }) => splitList(prelude).length > 1 && splitList(prelude).includes(`&[data-variant="${variant}"]`)).map(declarations))

const tokenRule = (selector) => declarations(sheet.find(({ prelude }) => splitList(prelude).includes(selector)))
const SKINS = skinNames(tokens)
const MODES = ['light', 'dark']
const MIN_CONTRAST = 4.5

const colour = (rgb) => ({ rgb, luminance: relativeLuminance(...rgb) })
const paintedColours = new Map()
function painted(value) {
  if (!paintedColours.has(value)) paintedColours.set(value, colour(paint(value)))
  return paintedColours.get(value)
}

function readSchemes(skin, surface, vars) {
  function resolve(value) {
    if (value === 'transparent') return resolve(vars['--ui-background'])
    const ref = /^var\((--[\w-]+)\)$/.exec(value)
    if (ref) return resolve(vars[ref[1]])
    const pair = /^light-dark\((hsl\([^)]*\)), (hsl\([^)]*\))\)$/.exec(value)
    if (!pair) throw new Error(`Cannot read button colour ${value} in ${skin}/${surface}`)
    return [painted(pair[1]), painted(pair[2])]
  }
  const [lightInk, darkInk] = resolve(vars.color)
  const [lightGround, darkGround] = resolve(vars.background)
  return {
    light: { ink: lightInk, ground: lightGround },
    dark: { ink: darkInk, ground: darkGround },
  }
}

// Every look a button takes, each with the four states that change its colours. Focus changes neither the label nor
// the fill (held below), so it adds no colour change of its own.
const quiet = { ...rest, ...ghost }
const LOOKS = [
  { variant: 'secondary', idle: rest, off: disabled },
  { variant: 'quiet', idle: quiet, off: { ...disabled, ...disabledGhost } },
  { variant: 'solid', idle: { ...rest, ...shared('solid'), ...solid }, off: disabled },
  { variant: 'destructive', idle: { ...rest, ...shared('destructive'), ...destructive }, off: disabled },
]
const statesOf = ({ idle, off }) => ({
  rest: idle,
  hover: { ...idle, ...hover },
  pressed: { ...idle, ...hover, ...pressed },
  disabled: { ...idle, ...off },
})

// The transition a style asks for, as { property: 'duration delay easing' } for the label (color) and the fill
// (background-color). A transition runs on the style it goes to, so this is read on the destination.
const TIME = /^-?[\d.]+m?s$/
function transitionsOf(props) {
  const value = props.transition ?? 'none'
  const out = {}
  if (value === 'none') return out
  for (const item of value.split(/,(?![^(]*\))/)) {
    const words = item.trim().split(/\s+(?![^(]*\))/)
    const [duration = '0s', delay = '0s'] = words.filter((w) => TIME.test(w))
    const name = words.find((w) => !TIME.test(w) && /^[a-z-]+$/.test(w) && !/^(ease|linear|step)/.test(w)) ?? 'all'
    const timing = `${duration} ${delay} ${words.filter((w) => !TIME.test(w) && w !== name).join(' ')}`.trim()
    const ms = parseFloat(duration) * (duration.endsWith('ms') ? 1 : 1000)
    for (const property of ['color', 'background-color']) {
      const names = property === 'background-color' ? ['all', 'background', property] : ['all', property]
      if (names.includes(name)) {
        if (ms > 0) out[property] = timing
        else delete out[property]
      }
    }
  }
  return out
}

const variants = LOOKS.map((look) => ({
  variant: look.variant,
  states: Object.entries(statesOf(look)).map(([name, props]) => ({ name, props, transitions: transitionsOf(props) })),
}))
const surfaces = SURFACES.map((surface) => ({ surface, vars: tokenRule(`[data-surface="${surface}"]`) }))
const buttonCases = SKINS.flatMap((skin) => {
  const skinVars = tokenRule(`[data-skin="${skin}"]`)
  return surfaces.flatMap(({ surface, vars }) => variants.map(({ variant, states }) => ({
    skin,
    surface,
    variant,
    states: states.map(({ name, props, transitions }) => ({
      name,
      transitions,
      ...readSchemes(skin, surface, { ...skinVars, ...vars, ...props }),
    })),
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

const lerp = (from, to, t) => from + (to - from) * t
function luminanceBound(from, to, increasingProgress, decreasingProgress) {
  if (from === to) return to.luminance
  const [r, g, b] = from.rgb
  const [red, green, blue] = to.rgb
  return relativeLuminance(
    lerp(r, red, r <= red ? increasingProgress : decreasingProgress),
    lerp(g, green, g <= green ? increasingProgress : decreasingProgress),
    lerp(b, blue, b <= blue ? increasingProgress : decreasingProgress),
  )
}

function contrastDip(from, to, transitions) {
  const inkStart = transitions.color ? from.ink : to.ink
  const groundStart = transitions['background-color'] ? from.ground : to.ground
  const inkMoves = inkStart !== to.ink
  const groundMoves = groundStart !== to.ground
  if (!inkMoves && !groundMoves) {
    const ratio = contrastFromLuminance(to.ink.luminance, to.ground.luminance)
    return ratio < MIN_CONTRAST ? `${ratio.toFixed(2)}:1` : undefined
  }

  const shared = inkMoves && groundMoves && transitions.color === transitions['background-color']
  let remainingSubdivisions = 128
  // Legacy hsl() lerps in sRGB. Each channel stays between its interval endpoints, and WCAG luminance
  // increases with each channel. The closest ends of disjoint luminance ranges therefore lower-bound
  // contrast over the entire interval, including any interior minimum. If the ranges cannot prove 4.5:1,
  // sample the midpoint and bisect. Use one progress for matching timings and independent ranges for
  // different timings. Fail if the subdivision budget runs out before the bound proves the interval safe.
  function check(inkLo, inkHi, groundLo, groundHi) {
    const inkMin = luminanceBound(inkStart, to.ink, inkLo, inkHi)
    const inkMax = luminanceBound(inkStart, to.ink, inkHi, inkLo)
    const groundMin = luminanceBound(groundStart, to.ground, groundLo, groundHi)
    const groundMax = luminanceBound(groundStart, to.ground, groundHi, groundLo)
    if (inkMin >= groundMax && contrastFromLuminance(inkMin, groundMax) >= MIN_CONTRAST) return
    if (groundMin >= inkMax && contrastFromLuminance(groundMin, inkMax) >= MIN_CONTRAST) return

    const inkMid = (inkLo + inkHi) / 2
    const groundMid = (groundLo + groundHi) / 2
    const ratio = contrastFromLuminance(
      luminanceBound(inkStart, to.ink, inkMid, inkMid),
      luminanceBound(groundStart, to.ground, groundMid, groundMid),
    )
    if (ratio < MIN_CONTRAST) return `${ratio.toFixed(2)}:1`
    if (--remainingSubdivisions === 0) return `could not prove ${MIN_CONTRAST}:1 across the transition`
    if (shared) {
      return check(inkLo, inkMid, groundLo, groundMid) ?? check(inkMid, inkHi, groundMid, groundHi)
    }
    if (inkHi - inkLo >= groundHi - groundLo) {
      return check(inkLo, inkMid, groundLo, groundHi) ?? check(inkMid, inkHi, groundLo, groundHi)
    }
    return check(inkLo, inkHi, groundLo, groundMid) ?? check(inkLo, inkHi, groundMid, groundHi)
  }
  return check(inkMoves ? 0 : 1, 1, groundMoves ? 0 : 1, 1)
}

it('keeps every button variant\'s words at 4.5:1 at every point of every colour change, between states and between schemes', () => {
  const failures = []
  const counts = { 'state changes': 0, 'scheme changes': 0 }
  for (const { skin, surface, variant, states } of buttonCases) {
    const change = (from, fromMode, to, toMode) => {
      const dip = contrastDip(from[fromMode], to[toMode], to.transitions)
      if (dip === undefined) return
      const label = fromMode === toMode ? `${fromMode} ${from.name} → ${to.name}` : `${from.name} ${fromMode} → ${toMode}`
      failures.push(`${variant} ${skin}/${surface} ${label}: ${dip}`)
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

it('reads a transition as the browser runs it', () => {
  expect(transitionsOf({ transition: 'none' })).toEqual({})
  expect(transitionsOf({ transition: 'background-color 120ms ease-out, border-color 120ms ease-out, color 120ms ease-out' }))
    .toEqual({ color: '120ms 0s ease-out', 'background-color': '120ms 0s ease-out' })
  expect(transitionsOf({ transition: 'background 0.2s cubic-bezier(0.2, 0, 0, 1)' })).toEqual({ 'background-color': '0.2s 0s cubic-bezier(0.2, 0, 0, 1)' })
  expect(transitionsOf({ transition: 'all 0s, color 80ms' })).toEqual({ color: '80ms 0s' })
})

it('finds dips inside a colour change, including when the label and fill move on different timings', () => {
  const synced = transitionsOf({ transition: 'color 1s, background-color 1s' })
  const fillOnly = transitionsOf({ transition: 'background-color 1s' })
  const look = (ink, ground) => ({ ink: colour(ink), ground: colour(ground) })
  const grey = (value) => [value, value, value]
  // A label and fill that swap brightness cross at 1:1 on the way however they ease.
  const lightLabel = look(grey(1), grey(0))
  const darkLabel = look(grey(0), grey(1))
  expect(contrastDip(lightLabel, darkLabel, {})).toBeUndefined()
  expect(contrastDip(lightLabel, darkLabel, synced)).toBe('1.00:1')
  expect(contrastDip(lightLabel, darkLabel, fillOnly)).toMatch(/^\d\.\d{2}:1$/)

  // Red and green each clear 4.5:1 on black. The label between them is darker.
  const redLabel = look([1, 0, 0], grey(0))
  const greenLabel = { ink: colour([0, 0.6, 0]), ground: redLabel.ground }
  expect(contrastDip(redLabel, greenLabel, synced)).toBe('2.96:1')

  const darkFill = look(grey(0.75), grey(0))
  const lightFill = look(grey(1), grey(0.35))
  expect(contrastDip(darkFill, lightFill, synced)).toBeUndefined()
  expect(contrastDip(darkFill, lightFill, transitionsOf({ transition: 'color 2s, background-color 1s' })))
    .toMatch(/^\d\.\d{2}:1$/)
})

it('draws the focus ring without moving the button\'s label or fill', () => {
  const focus = []
  const walk = (blocks) => {
    for (const block of blocks) {
      if (/:focus-visible/.test(block.prelude ?? '') && /\[data-slot(="button")?\]/.test(block.prelude)) focus.push(declarations(block))
      walk(block.blocks)
    }
  }
  walk(textBlocks(base))
  walk(textBlocks(css))
  expect(focus.length).toBeGreaterThanOrEqual(2)
  for (const rule of focus) for (const property of ['color', 'background', 'background-color']) expect(rule).not.toHaveProperty(property)
})

it('switches the secondary and quiet button colours together when the scheme changes', () => {
  const { states } = buttonCases.find(({ skin, surface, variant }) => skin === 'evergreen' && surface === 'base' && variant === 'quiet')
  const { dark, light } = states.find(({ name }) => name === 'rest')
  const previousInkOnNewGround = contrastFromLuminance(dark.ink.luminance, light.ground.luminance).toFixed(2)
  expect(quiet.transition, `Quiet text left in the dark scheme on the light surface reads at ${previousInkOnNewGround}:1`).toBe('none')
  expect(rest.transition, 'Secondary text and fill cross in luminance if both animate between schemes').toBe('none')
})
