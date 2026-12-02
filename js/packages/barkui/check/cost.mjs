// THROWAWAY instrumentation (never to land): what each step of a reading costs, by part, light and kind.
export const COST = {}
const TAGS = new WeakMap()
export const setTag = (page, tag) => TAGS.set(page, tag)
export const tagOf = (page) => TAGS.get(page) ?? 'other'
export const add = (part, tag, kind, step, ms) => {
  const k = `${part}|${tag}|${kind}`
  const c = (COST[k] ??= { n: 0, noGraphic: 0, noUnder: 0, steps: {} })
  c.steps[step] = (c.steps[step] ?? 0) + ms
}
export const bump = (part, tag, kind, what) => {
  const k = `${part}|${tag}|${kind}`
  const c = (COST[k] ??= { n: 0, noGraphic: 0, noUnder: 0, steps: {} })
  c[what]++
}
export const costLines = (part) =>
  Object.entries(COST)
    .filter(([k]) => k.startsWith(`${part}|`))
    .map(([k, c]) => {
      const total = Object.values(c.steps).reduce((a, b) => a + b, 0)
      const steps = Object.entries(c.steps).map(([s, ms]) => `${s} ${(ms / 1000).toFixed(1)}s (${c.n ? (ms / c.n).toFixed(0) : 0}ms each, ${total ? Math.round((100 * ms) / total) : 0}%)`).join('; ')
      return `COST ${k}: ${c.n} readings, ${c.noGraphic} with no graphic, ${c.noUnder} with no see-through open box; page-time ${(total / 1000).toFixed(1)}s, ${c.n ? (total / c.n).toFixed(0) : 0}ms each: ${steps}`
    })
