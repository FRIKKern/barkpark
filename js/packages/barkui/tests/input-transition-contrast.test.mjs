import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { contrastFromLuminance, relativeLuminance } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { splitList } from '../check/selectors.mjs'
import { textBlocks } from '../check/sheet-text.mjs'

function readRules(css) {
  function read(blocks) {
    return blocks.map(({ declarations, blocks: children, prelude }) => ({
      prelude,
      declarations: declarations.flatMap((text) => {
        const match = /^\s*([-\w]+)\s*:\s*([^]*)$/.exec(text.replace(/\/\*[^]*?\*\//g, ''))
        return match ? [[match[1].startsWith('--') ? match[1] : match[1].toLowerCase(), match[2].replace(/\s*!\s*important\s*$/i, '').trim()]] : []
      }),
      children: read(children),
    }))
  }
  return read(textBlocks(css, { ownDeclarations: true }))
}

function flatten(rules, parent = '') {
  return rules.flatMap((rule) => {
    const path = (parent + ' ' + rule.prelude).trim()
    return [{ ...rule, path }, ...flatten(rule.children, path)]
  })
}
const tokens = readFileSync(tokensPath, 'utf8')
const sheet = readRules(tokens)
const base = flatten(readRules(readFileSync(new URL('../css/base.css', import.meta.url), 'utf8')))
const parts = new URL(process.env.BARKUI_IN_WALK ? './source-parts/' : '../parts/', import.meta.url)
const MODES = ['light', 'dark']
// The toggle's eye and the stepper's plus and minus are icons in currentColor.
const MIN_CONTRAST = 3
const COLOR_PAIR = ['color', 'background-color']
const PAINT_PROPERTIES = [...COLOR_PAIR, 'background', 'background-image', 'fill', 'stroke']
const TIME = /^-?(?:\d+\.?\d*|\.\d+)m?s$/
const EASING = /^(?:ease(?:-in|-out|-in-out)?|linear|step-start|step-end|(?:cubic-bezier|linear|steps)\([^]*\))$/
const TRANSITION = /^(-webkit-)?transition(?:-|$)/
const CSS_WIDE = /^(all|inherit|initial|revert|revert-layer|unset)$/

function shorthand(value) {
  return splitList(value.toLowerCase()).map((item) => {
    const words = item.match(/[\w-]+\([^)]*\)|[^\s]+/g) ?? []
    const [duration = '0s', delay = '0s'] = words.filter((word) => TIME.test(word))
    const easing = words.find((word) => EASING.test(word)) ?? 'ease'
    const property = words.find((word) => !TIME.test(word) && !EASING.test(word) && !/^(normal|allow-discrete)$/.test(word)) ?? 'all'
    return { property, duration, delay, 'timing-function': easing }
  })
}

function resolveVars(value, vars, seen = []) {
  return value.replace(/var\(\s*(--[\w-]+)\s*(?:,\s*((?:[^()]|\([^()]*\))*))?\)/gi, (_, name, fallback) => {
    const replacement = vars[name] ?? fallback?.trim()
    if (replacement === undefined || seen.includes(name)) throw new Error(`Cannot resolve ${name} in ${value}`)
    return resolveVars(replacement, vars, [...seen, name])
  })
}

function targets(property, pair) {
  return property === 'all' || property === pair || (property === 'background' && pair === 'background-color')
}

// Expand shorthand and longhands in declaration order. CSS repeats short timing lists to match transition-property.
function transitionsOf(declarations, vars = {}) {
  const settings = { property: ['all'], duration: ['0s'], delay: ['0s'], 'timing-function': ['ease'] }
  for (const [name, raw] of declarations) {
    if (!TRANSITION.test(name)) continue
    const value = resolveVars(raw, vars).toLowerCase()
    if (value.includes('var(')) throw new Error(`Cannot read transition value ${value}`)
    const property = name.replace(/^(?:-webkit-)?transition-?/, '')
    if (!property) {
      const items = shorthand(value)
      for (const key of Object.keys(settings)) settings[key] = items.map((item) => item[key])
    } else if (Object.hasOwn(settings, property)) {
      settings[property] = splitList(value)
    }
  }
  const at = (key, i) => settings[key][i % settings[key].length]
  const out = {}
  for (const pair of COLOR_PAIR) {
    const i = settings.property.findLastIndex((property) => targets(property, pair))
    if (i === -1) continue
    const duration = at('duration', i)
    const delay = at('delay', i)
    if (!TIME.test(duration) || !TIME.test(delay)) throw new Error(`Cannot read transition times ${duration} and ${delay}`)
    const ms = (time) => parseFloat(time) * (time.endsWith('ms') ? 1 : 1000)
    if (ms(duration) > 0 || ms(delay) > 0) out[pair] = `${ms(duration)} ${ms(delay)} ${at('timing-function', i)}`
  }
  return out
}

// A declaration in one rule can join timings in another rule. Permit timings only when the same
// rule explicitly limits its transition targets to unrelated properties, such as an input's border-color.
function transitionFindings({ declarations, path }) {
  const entries = declarations.filter(([name]) => TRANSITION.test(name))
  const properties = ([name, value]) => {
    if (name === 'transition-property' || name === '-webkit-transition-property') return splitList(value.toLowerCase())
    if (name === 'transition' || name === '-webkit-transition') return shorthand(value).map(({ property }) => property)
    return []
  }
  const safe = (property) => /^[a-z][a-z-]*$/.test(property) && !CSS_WIDE.test(property) && !PAINT_PROPERTIES.includes(property)
  const explicit = entries.flatMap(properties)
  return entries.flatMap((entry) => {
    const [name, value] = entry
    const own = properties(entry)
    const declared = own.length ? own : explicit
    if (value.toLowerCase() === 'none') return []
    if (!/\bvar\(/i.test(value) && declared.length && declared.every(safe)) return []
    return [`${path} { ${name}: ${value} }`]
  })
}

const colour = (rgb) => ({ rgb, luminance: relativeLuminance(...rgb) })
const painted = new Map()
function readSchemes(ink, ground, vars, view) {
  function resolve(value) {
    const pair = /^light-dark\((hsl\([^)]*\)),\s*(hsl\([^)]*\))\)$/.exec(resolveVars(value, vars))
    if (!pair) throw new Error(`Cannot read ${value} as a light/dark colour in ${view}`)
    return pair.slice(1).map((value) => {
      if (!painted.has(value)) painted.set(value, colour(paint(value)))
      return painted.get(value)
    })
  }
  const [lightInk, darkInk] = resolve(ink)
  const [lightGround, darkGround] = resolve(ground)
  return { light: { ink: lightInk, ground: lightGround }, dark: { ink: darkInk, ground: darkGround } }
}

const lerp = (from, to, t) => from + (to - from) * t
function luminanceBound(from, to, increasingProgress, decreasingProgress) {
  if (from === to) return to.luminance
  return relativeLuminance(...from.rgb.map((channel, i) => {
    const destination = to.rgb[i]
    return lerp(channel, destination, channel <= destination ? increasingProgress : decreasingProgress)
  }))
}

// Adapted from #36266 (252afd1b). Legacy hsl() interpolates in sRGB, and luminance increases with each
// channel. The closest ends of disjoint luminance ranges bound contrast over the interval. If they cannot
// prove the threshold, sample the midpoint and subdivide. Different timings get independent progress ranges.
function contrastDip(from, to, transitions) {
  const inkStart = transitions.color ? from.ink : to.ink
  const groundStart = transitions['background-color'] ? from.ground : to.ground
  const inkMoves = inkStart !== to.ink
  const groundMoves = groundStart !== to.ground
  const shared = inkMoves && groundMoves && transitions.color === transitions['background-color']
  const end = contrastFromLuminance(to.ink.luminance, to.ground.luminance)
  if (!inkMoves && !groundMoves) return end < MIN_CONTRAST ? end : undefined

  // With the same progress, a reversal in relative brightness crosses exactly 1:1.
  const startDifference = inkStart.luminance - groundStart.luminance
  const endDifference = to.ink.luminance - to.ground.luminance
  if ((shared || !inkMoves || !groundMoves) && startDifference * endDifference <= 0) return 1
  const start = contrastFromLuminance(inkStart.luminance, groundStart.luminance)
  if (Math.min(start, end) < MIN_CONTRAST) return Math.min(start, end)

  let remaining = 128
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
    if (ratio < MIN_CONTRAST) return ratio
    if (--remaining === 0) return `could not prove ${MIN_CONTRAST}:1`
    if (shared) return check(inkLo, inkMid, groundLo, groundMid) ?? check(inkMid, inkHi, groundMid, groundHi)
    if (inkHi - inkLo >= groundHi - groundLo) {
      return check(inkLo, inkMid, groundLo, groundHi) ?? check(inkMid, inkHi, groundLo, groundHi)
    }
    return check(inkLo, inkHi, groundLo, groundMid) ?? check(inkLo, inkHi, groundMid, groundHi)
  }
  return check(inkMoves ? 0 : 1, 1, groundMoves ? 0 : 1, 1)
}

const tokenRule = (selector) => sheet.find(({ prelude }) => splitList(prelude).includes(selector)).declarations
const views = skinNames(tokens).flatMap((skin) => SURFACES.map((surface) => ({
  view: `${skin}/${surface}`,
  vars: Object.fromEntries([...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`)]),
})))

const HOVER = '&:hover:not([data-disabled])'
const DISABLED = '&[data-disabled]'
const PARTS = [
  {
    name: 'password-input', slots: ['password-input-toggle'], minRules: 10,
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

for (const { name, slots, minRules, states } of PARTS) {
  const sheet = readRules(readFileSync(new URL(`${name}/part.css`, parts), 'utf8'))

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
              record('state', `${label} ${mode} ${from.name} → ${to.name}`, contrastDip(from[mode], to[mode], to.transitions))
            }
            const other = mode === 'light' ? 'dark' : 'light'
            record('scheme', `${label} ${from.name} ${mode} → ${other}`, contrastDip(from[mode], from[other], from.transitions))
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
    // Keep a named ancestor in the path so nested rules such as & svg are checked too.
    const namesPart = new RegExp(`\\b${name}\\b`, 'i')
    const namedBase = base.filter(({ path }) => namesPart.test(path))
    expect([...partRules, ...namedBase].flatMap(transitionFindings)).toEqual([])
  })
}

it('reads longhand timings and a variable shorthand on the destination style', () => {
  expect(transitionsOf([
    ['transition', 'none'],
    ['transition-property', 'color, background, border-color'],
    ['transition-duration', '120ms, 0.2s'],
    ['transition-timing-function', 'ease-out'],
  ])).toEqual({ color: '120 0 ease-out', 'background-color': '200 0 ease-out' })
  expect(transitionsOf([['transition', 'var(--fade)']], {
    '--fade': 'color 120ms ease-out, background-color 120ms ease-out',
  })).toEqual({ color: '120 0 ease-out', 'background-color': '120 0 ease-out' })
  expect(transitionsOf([['transition-property', 'color'], ['transition-duration', '120ms'], ['transition', 'none']])).toEqual({})
})

it('rejects a nested longhand, a variable shorthand and timings without an explicit target', () => {
  const found = flatten(readRules(`
    a { transition: border-color 120ms; &:hover { transition-property: color; transition-duration: 120ms } }
    b { transition: var(--fade); }
    c { transition-duration: 120ms; }
    d { transition-property: border-color; transition-duration: 120ms; }
    e { & svg { width: 1rem } transition: stroke 120ms }
  `)).flatMap(transitionFindings)
  expect(found).toEqual([
    'a &:hover { transition-property: color }', 'a &:hover { transition-duration: 120ms }',
    'b { transition: var(--fade) }', 'c { transition-duration: 120ms }', 'e { transition: stroke 120ms }',
  ])
})

it('finds an interior contrast dip between two readable colours', () => {
  const ground = colour([0, 0, 0])
  const red = { ink: colour([1, 0, 0]), ground }
  const green = { ink: colour([0, 0.6, 0]), ground }
  expect(contrastDip(green, red, {})).toBeUndefined()
  expect(contrastDip(red, green, {})).toBeUndefined()
  expect(contrastDip(red, green, transitionsOf([['transition', 'color 1s']]))).toBeCloseTo(2.96)
})
