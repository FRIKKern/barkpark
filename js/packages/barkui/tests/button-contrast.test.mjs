import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { contrast } from '../../../../design/derive.mjs'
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
const views = SKINS.flatMap((skin) => SURFACES.flatMap((surface) => ['light', 'dark'].map((mode) => ({ skin, surface, mode }))))

function colours(skin, surface, mode, properties) {
  const vars = { ...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`), ...properties }
  function resolve(value) {
    if (value === 'transparent') return resolve(vars['--ui-background'])
    const ref = /^var\((--[\w-]+)\)$/.exec(value)
    if (ref) return resolve(vars[ref[1]])
    const pair = /^light-dark\((hsl\([^)]*\)), (hsl\([^)]*\))\)$/.exec(value)
    if (!pair) throw new Error(`Cannot read button colour ${value} in ${skin}/${mode}/${surface}`)
    return paint(pair[mode === 'light' ? 1 : 2])
  }
  return { ink: resolve(properties.color), ground: resolve(properties.background) }
}

// Every look a button takes, each with the four states that change its colours. Focus changes neither the label nor
// the fill (held below), so it adds no colour change of its own.
const LOOKS = [
  { variant: 'secondary', idle: rest, off: disabled },
  { variant: 'quiet', idle: { ...rest, ...ghost }, off: { ...disabled, ...disabledGhost } },
  { variant: 'solid', idle: { ...rest, ...shared('solid'), ...solid }, off: disabled },
  { variant: 'destructive', idle: { ...rest, ...shared('destructive'), ...destructive }, off: disabled },
]
const statesOf = ({ idle, off }) => ({
  rest: idle,
  hover: { ...idle, ...hover },
  pressed: { ...idle, ...hover, ...pressed },
  disabled: { ...idle, ...off },
})

it('keeps every button variant\'s words at 4.5:1 on every skin and surface in both schemes', () => {
  const failures = []
  let read = 0
  for (const look of LOOKS) {
    for (const [state, props] of Object.entries(statesOf(look))) {
      for (const { skin, surface, mode } of views) {
        const { ink, ground } = colours(skin, surface, mode, props)
        const ratio = contrast(ink, ground)
        read++
        if (ratio < 4.5) failures.push(`${skin}/${mode}/${surface} ${look.variant} ${state}: ${ratio.toFixed(2)}:1`)
      }
    }
  }
  // 4 variants × 4 states × 6 skins × 4 surfaces × 2 schemes; a skin or surface the sheet adds only raises it.
  expect(read).toBeGreaterThanOrEqual(4 * 4 * 6 * 4 * 2)
  expect(failures).toEqual([])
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

const STEPS = 48
const mix = (a, b, t) => a.map((x, i) => x + (b[i] - x) * t)
// The lowest contrast on the way from one settled look to another. Legacy colours (hsl()) interpolate in sRGB, and
// light-dark() gives back the hsl() it picks. Label and fill on one timing move at one progress; on two timings
// every pair of progresses is read; one that does not animate is at its new colour from the first frame.
function worstOnTheWay(from, to, transitions) {
  const ink = transitions.color, ground = transitions['background-color']
  const progress = Array.from({ length: STEPS + 1 }, (_, i) => i / STEPS)
  const pairs = ink && ground && ink === ground ? progress.map((t) => [t, t])
    : progress.flatMap((s) => progress.map((t) => [ink ? s : 1, ground ? t : 1]))
  let worst = Infinity
  for (const [s, t] of pairs) worst = Math.min(worst, contrast(mix(from.ink, to.ink, s), mix(from.ground, to.ground, t)))
  return worst
}

it('keeps every button variant\'s words at 4.5:1 at every point of every colour change, between states and between schemes', () => {
  const failures = []
  const counts = { 'state changes': 0, 'scheme changes': 0 }
  for (const look of LOOKS) {
    const states = statesOf(look)
    const names = Object.keys(states)
    for (const skin of SKINS) {
      for (const surface of SURFACES) {
        const change = (kind, label, [fromState, fromMode], [toState, toMode]) => {
          counts[kind]++
          const from = colours(skin, surface, fromMode, states[fromState])
          const to = colours(skin, surface, toMode, states[toState])
          const worst = worstOnTheWay(from, to, transitionsOf(states[toState]))
          if (worst < 4.5) failures.push(`${look.variant} ${skin}/${surface} ${label}: ${worst.toFixed(2)}:1`)
        }
        for (const mode of ['light', 'dark']) {
          for (const a of names) for (const b of names) if (a !== b) change('state changes', `${mode} ${a} → ${b}`, [a, mode], [b, mode])
        }
        for (const state of names) {
          change('scheme changes', `${state} light → dark`, [state, 'light'], [state, 'dark'])
          change('scheme changes', `${state} dark → light`, [state, 'dark'], [state, 'light'])
        }
      }
    }
  }
  console.log(`button colour changes read: ${counts['state changes']} between states, ${counts['scheme changes']} between schemes`)
  // 4 variants × 6 skins × 4 surfaces × (12 ordered state pairs × 2 schemes, or 4 states × 2 directions).
  expect(counts['state changes']).toBeGreaterThanOrEqual(4 * 6 * 4 * 24)
  expect(counts['scheme changes']).toBeGreaterThanOrEqual(4 * 6 * 4 * 8)
  expect(failures).toEqual([])
})

it('reads a transition as the browser runs it', () => {
  expect(transitionsOf({ transition: 'none' })).toEqual({})
  expect(transitionsOf({ transition: 'background-color 120ms ease-out, border-color 120ms ease-out, color 120ms ease-out' }))
    .toEqual({ color: '120ms 0s ease-out', 'background-color': '120ms 0s ease-out' })
  expect(transitionsOf({ transition: 'background 0.2s cubic-bezier(0.2, 0, 0, 1)' })).toEqual({ 'background-color': '0.2s 0s cubic-bezier(0.2, 0, 0, 1)' })
  expect(transitionsOf({ transition: 'all 0s, color 80ms' })).toEqual({ color: '80ms 0s' })
  // A label and fill that swap brightness cross at 1:1 on the way however they ease.
  const lightLabel = { ink: [1, 1, 1], ground: [0, 0, 0] }
  const darkLabel = { ink: [0, 0, 0], ground: [1, 1, 1] }
  expect(worstOnTheWay(lightLabel, darkLabel, {})).toBe(21)
  expect(worstOnTheWay(lightLabel, darkLabel, transitionsOf({ transition: 'color 1s, background-color 1s' }))).toBeCloseTo(1)
  expect(worstOnTheWay(lightLabel, darkLabel, transitionsOf({ transition: 'background-color 1s' }))).toBe(1)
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
  const quiet = { ...rest, ...ghost }
  const dark = colours('evergreen', 'base', 'dark', quiet)
  const light = colours('evergreen', 'base', 'light', quiet)
  const previousInkOnNewGround = contrast(dark.ink, light.ground).toFixed(2)
  expect(quiet.transition, `Quiet text left in the dark scheme on the light surface reads at ${previousInkOnNewGround}:1`).toBe('none')
  expect(rest.transition, 'Secondary text and fill cross in luminance if both animate between schemes').toBe('none')
})
