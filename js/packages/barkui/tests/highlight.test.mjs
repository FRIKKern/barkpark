// Highlighted rows (check/highlight.mjs, docs/PARTS.md "Highlighted rows"): no part draws a bar on a highlighted
// row, the quiet step is held to the sheet's, and what the keys' drive makes of what it found.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { discoverParts } from '../build/parts.mjs'
import { root } from '../build/showroom.mjs'
import { holdsRows, keyVerdict, STEP, STEP_L } from '../check/highlight.mjs'

const parts = discoverParts(join(import.meta.dirname, '..', 'parts'))

describe('a highlighted row', () => {
  it('draws no bar in any part: no rule on a highlighted row gives it a ::before, an ::after, a side edge or an inset shadow', () => {
    const rule = /\[data-highlighted\][^{]*\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}/g
    const drawn = parts.flatMap((p) =>
      [...p.css.matchAll(rule)]
        .filter((m) => /::(before|after)|&::|border-inline(-(start|end))?(-width)?\s*:|border-(left|right)(-width)?\s*:|box-shadow:\s*inset/.test(m[0]))
        .map((m) => `${p.name}: ${m[0].slice(0, m[0].indexOf('{')).trim()}`),
    )
    expect(drawn).toEqual([])
  })
})

describe('the quiet step', () => {
  it("is the sheet's step a person sees, STEP and STEP_L in design/emit/barkui-states.mjs", () => {
    const text = readFileSync(join(root, '..', '..', '..', 'design', 'emit', 'barkui-states.mjs'), 'utf8')
    expect(Number(text.match(/export const STEP = ([\d.]+);/)[1])).toBe(STEP)
    expect(Number(text.match(/export const STEP_L = ([\d.]+);/)[1])).toBe(STEP_L)
  })
})

describe("the keys' drive", () => {
  const row = (slot, o) => ({ at: `div#${slot}-x "X"`, slot, focus: 'input#box ""', onRow: false, driven: false, ...o })
  it('passes rows with focus on them and rows a text box points at', () => {
    expect(keyVerdict([row('menu-item', { onRow: true }), row('command-item', { driven: true })])).toEqual([])
  })
  it('fails a row whose highlight moves while focus stays where nothing points at it', () => {
    expect(keyVerdict([row('select-item')])).toEqual([expect.stringMatching(/keys move the highlight to div#select-item-x "X" while focus stays in input#box "", .*: a screen reader is not told where the keys are$/)])
  })
  it('drives only parts whose example holds a row', () => {
    expect(holdsRows('<div role="option">A</div>')).toBe(true)
    expect(holdsRows('<button type="button">A</button>')).toBe(false)
  })
})
