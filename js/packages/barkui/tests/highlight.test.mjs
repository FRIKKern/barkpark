// Highlighted rows (check/highlight.mjs, docs/PARTS.md "Highlighted rows"): the rows that need the ink bar, held as
// an exact set, the quiet step held to the sheet's, and what the keys' drive makes of what it found.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { discoverParts } from '../build/parts.mjs'
import { root } from '../build/showroom.mjs'
import { BAR_ROWS, holdsRows, keyVerdict, ROW_ROLES, STEP, STEP_L } from '../check/highlight.mjs'

const parts = discoverParts(join(import.meta.dirname, '..', 'parts'))
const ROW = new RegExp(`<[^>]*\\brole="(?:${ROW_ROLES.join('|')})"[^>]*>`, 'g')
const slotsOf = (html) => [...new Set([...html.matchAll(ROW)].map((m) => m[0].match(/data-slot="([^"]+)"/)?.[1]).filter(Boolean))]
// The BAR_ROWS slots among the parts in this folder (the walk of every part count, tests/counts.mjs, runs this file
// in copies of the package with fewer parts).
const present = BAR_ROWS.filter((slot) => parts.some((p) => slotsOf(p.example).includes(slot))).sort()

describe('the rows that need the ink bar', () => {
  it('are exactly the four lists whose focus stays in a text box', () => {
    expect([...BAR_ROWS].sort()).toEqual(['autocomplete-item', 'combobox-item', 'command-item', 'trigger-menu-item'])
  })
  it('are exactly the rows of the parts whose stage holds rows and a text box, so a fifth such part fails here', () => {
    const boxed = parts.filter((p) => holdsRows(p.example) && /<(input|textarea)\b/.test(p.example)).flatMap((p) => slotsOf(p.example))
    expect([...new Set(boxed)].sort()).toEqual(present)
  })
  it('each draw the bar in their part.css, and no other part does', () => {
    const drawn = parts.filter((p) => /\[data-highlighted\]:not\(\[data-disabled\]\) \{[^}]*&::before \{[^}]*inset-inline-start: 0;[^}]*inline-size: 2px;[^}]*background: var\(--ui-foreground\);/s.test(p.css)).map((p) => `${p.name}-item`)
    expect(drawn.filter((slot) => present.includes(slot) || !BAR_ROWS.includes(slot)).sort()).toEqual(present)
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
  it('passes rows with focus on them and the BAR_ROWS rows driven from a text box', () => {
    expect(keyVerdict([row('menu-item', { onRow: true }), row('command-item', { driven: true })], ['menu-item', 'command-item'])).toEqual([])
  })
  it('fails a row whose highlight moves while focus stays where nothing points at it', () => {
    expect(keyVerdict([row('select-item')], ['select-item'])).toEqual([expect.stringMatching(/keys move the highlight to div#select-item-x "X" while focus stays in input#box "", .*: the row needs the ink bar$/)])
  })
  it('fails a fifth slot driven from a text box that BAR_ROWS does not name', () => {
    expect(keyVerdict([row('listbox-item', { driven: true })], ['listbox-item'])).toEqual([expect.stringMatching(/listbox-item rows .* BAR_ROWS \(check\/highlight\.mjs\) does not name them/)])
  })
  it('fails a BAR_ROWS slot on the stage that the keys never drove from a text box', () => {
    expect(keyVerdict([], ['combobox-item'])).toEqual([expect.stringMatching(/names combobox-item, but the keys never moved its highlight/)])
  })
  it('drives only parts whose example holds a row', () => {
    expect(holdsRows('<div role="option">A</div>')).toBe(true)
    expect(holdsRows('<button type="button">A</button>')).toBe(false)
  })
})
