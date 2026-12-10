import { contrast } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { DEPTHS } from '../../../../design/emit/barkui-surfaces.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames } from '../build/showroom.mjs'
import { textBlocks } from './sheet-text.mjs'

const FLOOR = 3
const FILLS = ['muted', 'muted-hover', 'muted-pressed']

function alias(rules, selector, name) {
  const m = /^var\((--[\w-]+)\)$/.exec(rules.get(selector)?.[name])
  if (!m) throw new Error(`${selector} has no token reference for ${name}`)
  return m[1]
}

function colors(vars, skin, name) {
  const m = /^light-dark\((hsl\([\d.% ]+\)),\s*(hsl\([\d.% ]+\))\)$/.exec(vars?.[name])
  if (!m) throw new Error(`${skin} has no opaque light/dark colors for ${name}`)
  return m.slice(1).map(paint)
}

/** Read the shipped frame role (--ui-input) and the grounds the sheet points it at. */
export function frameReadings(css) {
  const rules = new Map()
  for (const { prelude, body } of textBlocks(css)) {
    const vars = Object.fromEntries([...body.matchAll(/(--[\w-]+):\s*([^;]+);/g)].map(([, name, value]) => [name, value.trim()]))
    for (const selector of prelude.split(',').map((s) => s.trim())) {
      rules.set(selector, { ...rules.get(selector), ...vars })
    }
  }

  const skins = skinNames(css)
  if (!skins.length) throw new Error('the tokens sheet names no skins')
  return SURFACES.flatMap((surface) => {
    const selector = `[data-surface="${surface}"]`
    const input = alias(rules, selector, '--ui-input')
    const depths = DEPTHS.map((n) => {
      const background = alias(rules, `[data-depth="${n}"]`, '--ui-background')
      return [`depth ${n}`, alias(rules, selector, background)]
    })
    const grounds = [
      ['ground', alias(rules, selector, '--ui-background')],
      ...depths,
      ...FILLS.map((fill) => [fill, alias(rules, selector, `--ui-${fill}`)]),
    ]
    return skins.flatMap((skin) => {
      const vars = rules.get(`[data-skin="${skin}"]`)
      const edges = colors(vars, skin, input)
      return grounds.flatMap(([ground, token]) => colors(vars, skin, token).map((rgb, i) => ({
        skin, scheme: i === 0 ? 'light' : 'dark', surface, ground, ratio: contrast(edges[i], rgb),
      })))
    })
  })
}

export function checkFrame(css, log) {
  const name = 'check: field frame (--ui-input)'
  try {
    const readings = frameReadings(css)
    const lowest = readings.reduce((a, b) => a.ratio < b.ratio ? a : b)
    const failures = readings.filter(({ ratio }) => ratio < FLOOR).length
    const at = `${lowest.skin}/${lowest.scheme}/${lowest.surface} on ${lowest.ground}`
    log(`${name} ${failures ? 'FAIL' : 'pass'} (${failures}/${readings.length} below ${FLOOR}:1, lowest ${lowest.ratio.toFixed(6)}:1 at ${at})`)
    return failures === 0
  } catch (e) {
    log(`${name} FAIL (${e.message})`)
    return false
  }
}
