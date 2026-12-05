// The knit corner (docs/decisions/0009-knit-corner.md): base.css names the knit boxes in each rule that cuts them,
// rings them or lifts the cut in forced colours. A box in one list and not another would be cut with no ring.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'

const css = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const lists = [...css.matchAll(/:(?:where|is)\(\s*((?:\[data-slot="[^"]+"\][^,)]*,\s*)+\[data-slot="[^"]+"\][^,)]*?)\s*\)/g)].map((m) =>
  m[1].split(',').map((s) => s.trim()).sort(),
)

describe('the knit boxes in css/base.css', () => {
  it('are one list in the cut, the forced-colours lift, the ring and its forced-colours rule', () => {
    expect(lists.length).toBe(4)
    for (const list of lists) expect(list).toEqual(lists[0])
    expect(lists[0]).toContain('[data-slot="button"]')
  })
  it('steps in by one token that one switch sets, soft by default', () => {
    expect(css).toMatch(/:root,\s*\[data-corner="soft"\] \{ --bark-corner: 4px; --bark-corner-step: 2px; \}/)
    for (const [name, reach] of [['stitch', '2px'], ['round', '6px'], ['square', '0px']])
      expect(css).toContain(`[data-corner="${name}"] { --bark-corner: ${reach};`)
  })
})
