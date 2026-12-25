import { readFileSync } from 'node:fs'
import { contrastFromLuminance, relativeLuminance } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { splitList } from '../check/selectors.mjs'
import { textBlocks } from '../check/sheet-text.mjs'

/** The motion names css/base.css sets on :root, so a transition that reads one is judged by its time and curve. */
export const MOTION_NAMES = Object.fromEntries(
  [...readFileSync(new URL('../css/base.css', import.meta.url), 'utf8').matchAll(/^    (--bark-motion-[a-z]+): ([^;]+);$/gm)].map((m) => [m[1], m[2]]),
)
const spellMotion = (value) => value.replace(/var\(\s*(--bark-motion-[a-z]+)\s*\)/g, (all, name) => MOTION_NAMES[name] ?? all)

export function readRules(css) {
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

export function flatten(rules, parent = '') {
  return rules.flatMap((rule) => {
    const path = (parent + ' ' + rule.prelude).trim()
    return [{ ...rule, path }, ...flatten(rule.children, path)]
  })
}

// Keep named ancestors in the path so nested rules are checked too.
export function namedRules(rules, name) {
  const namesPart = new RegExp(`\\b${name}\\b`, 'i')
  return rules.filter(({ path }) => namesPart.test(path))
}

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

export function resolveVars(value, vars, seen = []) {
  return value.replace(/var\(\s*(--[\w-]+)\s*(?:,\s*((?:[^()]|\([^()]*\))*))?\)/gi, (_, name, fallback) => {
    const replacement = vars[name] ?? fallback?.trim()
    if (replacement === undefined || seen.includes(name)) throw new Error(`Cannot resolve ${name} in ${value}`)
    return resolveVars(replacement, vars, [...seen, name])
  })
}

export function backgroundOf(declarations) {
  return declarations.findLast(([property]) => property === 'background' || property === 'background-color')?.[1]
}

function targets(property, pair) {
  return property === 'all' || property === pair || (property === 'background' && pair === 'background-color')
}

// Transitions use the destination style. Expand its shorthand and longhands in declaration order and
// repeat short timing lists to match transition-property.
export function transitionsOf(declarations, vars = {}) {
  const settings = { property: ['all'], duration: ['0s'], delay: ['0s'], 'timing-function': ['ease'] }
  for (const [name, raw] of declarations) {
    if (!TRANSITION.test(name)) continue
    const value = resolveVars(spellMotion(raw), vars).toLowerCase()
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
export function transitionFindings({ declarations, path }) {
  const entries = declarations.filter(([name]) => TRANSITION.test(name)).map(([name, value]) => [name, spellMotion(value)])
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

export const colour = (rgb) => ({ rgb, luminance: relativeLuminance(...rgb) })
const painted = new Map()
export function readSchemes(ink, ground, vars, view) {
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
export function contrastDip(from, to, transitions, minimum) {
  if (minimum <= 1) return
  const inkStart = transitions.color ? from.ink : to.ink
  const groundStart = transitions['background-color'] ? from.ground : to.ground
  const inkMoves = inkStart !== to.ink
  const groundMoves = groundStart !== to.ground
  const shared = inkMoves && groundMoves && transitions.color === transitions['background-color']
  const end = contrastFromLuminance(to.ink.luminance, to.ground.luminance)
  if (!inkMoves && !groundMoves) return end < minimum ? end : undefined

  // With the same progress, a reversal in relative brightness crosses exactly 1:1.
  const startDifference = inkStart.luminance - groundStart.luminance
  const endDifference = to.ink.luminance - to.ground.luminance
  if ((shared || !inkMoves || !groundMoves) && startDifference * endDifference <= 0) return 1
  const start = contrastFromLuminance(inkStart.luminance, groundStart.luminance)
  if (Math.min(start, end) < minimum) return Math.min(start, end)

  let remaining = 128
  function check(inkLo, inkHi, groundLo, groundHi) {
    const inkMin = luminanceBound(inkStart, to.ink, inkLo, inkHi)
    const inkMax = luminanceBound(inkStart, to.ink, inkHi, inkLo)
    const groundMin = luminanceBound(groundStart, to.ground, groundLo, groundHi)
    const groundMax = luminanceBound(groundStart, to.ground, groundHi, groundLo)
    if (inkMin >= groundMax && contrastFromLuminance(inkMin, groundMax) >= minimum) return
    if (groundMin >= inkMax && contrastFromLuminance(groundMin, inkMax) >= minimum) return

    const inkMid = (inkLo + inkHi) / 2
    const groundMid = (groundLo + groundHi) / 2
    const ratio = contrastFromLuminance(
      luminanceBound(inkStart, to.ink, inkMid, inkMid),
      luminanceBound(groundStart, to.ground, groundMid, groundMid),
    )
    if (ratio < minimum) return ratio
    if (--remaining === 0) return `could not prove ${minimum}:1`
    if (shared) return check(inkLo, inkMid, groundLo, groundMid) ?? check(inkMid, inkHi, groundMid, groundHi)
    if (inkHi - inkLo >= groundHi - groundLo) {
      return check(inkLo, inkMid, groundLo, groundHi) ?? check(inkMid, inkHi, groundLo, groundHi)
    }
    return check(inkLo, inkHi, groundLo, groundMid) ?? check(inkLo, inkHi, groundMid, groundHi)
  }
  return check(inkMoves ? 0 : 1, 1, groundMoves ? 0 : 1, 1)
}
