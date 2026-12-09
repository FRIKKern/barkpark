// The lists of check/motion.mjs hold where they are used: docs/PARTS.md says where motion may be declared in the
// sentence made from PLACES, and every restyle call names one of CHANGES, each of which has a caller.
import { readdirSync, readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { MOTION_ONLY } from '../build/vocabulary.mjs'
import { ACTS, CHANGES, LISTS, MOTION, MOTION_SENTENCE, motionRead } from '../check/motion.mjs'
import { scrollActs } from './scroll-acts.mjs'

const DIR = new URL('../check/', import.meta.url)
const checker = () => readdirSync(DIR).filter((f) => f.endsWith('.mjs') && !/-cases\.mjs$|^selftest\.mjs$/.test(f))

function checkerActs(file, source) {
  const acts = scrollActs(file, source)
  for (const [kind, { call, holds, through }] of Object.entries(ACTS)) {
    if (!call || through === file) continue
    for (const match of source.matchAll(call)) {
      const line = source.slice(0, match.index).split('\n').length
      acts.push({ kind, line, held: !holds || holds.test(match[1]) })
    }
  }
  return acts
}

describe('where motion may be declared', () => {
  it("is said in docs/PARTS.md in the sentence made from check/motion.mjs's PLACES", () => {
    const doc = readFileSync(new URL('../docs/PARTS.md', import.meta.url), 'utf8').replace(/\s+/g, ' ')
    expect(doc).toContain(MOTION_SENTENCE)
  })
})

describe("the checker's changes to a page's look", () => {
  it('each go through restyle under a name of CHANGES, and each name has a caller', () => {
    const callers = new Set()
    for (const f of checker()) {
      const text = readFileSync(new URL(f, DIR), 'utf8')
      for (const m of text.matchAll(/\brestyle\(\s*(['"`])((?:(?!\1).)*)\1/g)) callers.add(m[2])
    }
    const through = CHANGES.filter((c) => callers.has(c))
    console.log(`checker changes to a page's look: ${CHANGES.length}; through restyle: ${through.length}`)
    expect([...callers].filter((c) => !CHANGES.includes(c))).toEqual([])
    expect(through).toEqual(CHANGES)
  })

  it("are counted with the checker's acts, each made with the option that leaves the page at rest, and an act without it is red by name", { timeout: 20_000 }, () => {
    const at = Object.fromEntries(Object.keys(ACTS).map((k) => [k, 0]))
    const wrong = []
    // check/wall-plants.mjs holds library calls planted to be refused by the wall (check/acts.mjs), not acts.
    for (const f of checker().filter((f) => f !== 'motion.mjs' && f !== 'wall-plants.mjs')) {
      const text = readFileSync(new URL(f, DIR), 'utf8')
      for (const { kind, line, held } of checkerActs(f, text)) {
        at[kind]++
        if (!held) wrong.push(`check/${f}:${line}: ${kind} without its option (check/motion.mjs ACTS)`)
      }
    }
    console.log(`checker acts on a page: ${Object.values(at).filter(Boolean).length} kinds (${Object.entries(at).filter(([, n]) => n).map(([k, n]) => `${k} at ${n} places`).join(', ')}), each leaving the page at rest before the next read`)
    expect(wrong).toEqual([])
    expect(at['focus moved']).toBeGreaterThan(0)
    expect(at['a box scrolled into view']).toBeGreaterThan(0)
    expect(at['a box scrolled to a point']).toBeGreaterThan(0)
    expect(at['a key or the pointer used']).toBeGreaterThan(0)
  })
})

describe('the checker scroll count', () => {
  it('finds bare, bracketed and optional calls without counting text or reads of a scroll position', () => {
    const source = [
      'scrollTo ({ top: offset(1), behavior: "instant" })',
      'box?.["scrollIntoView"]?.({ ["behavior"]: `instant` });',
      '(window.scrollBy)({ behavior: "instant", top: 1 })',
      '// box.scrollIntoView()',
      'const example = "box.scrollBy(0, 1)"',
      'const at = box["scrollTop"]',
      'const scroll = { count: 0 }',
      'scroll.count++',
      'window["scroll" + "To"].call(window, { ...defaults, behavior: "instant" })',
      'const point = place.scroll ?? at',
    ].join('\n')
    expect(checkerActs('capture.mjs', source)).toEqual([
      { kind: 'a box scrolled to a point', line: 1, held: true },
      { kind: 'a box scrolled into view', line: 2, held: true },
      { kind: 'a box scrolled to a point', line: 3, held: true },
      { kind: 'a box scrolled to a point', line: 9, held: true },
    ])
  })

  it('names each scroll whose option is missing, overridden or unavailable', () => {
    const source = [
      'window["scroll"](0, 1)',
      'box.scrollIntoView({ nested: { behavior: \'instant\' } })',
      'box.scrollBy({ behavior: \'instant\', ...overrides })',
      'box["scrollLeft"] += 1',
      '++box.scrollTop',
      'const move = window.scrollBy.bind(window)',
      'const { scrollIntoView: show } = box',
      'window.scrollTo.apply(window, [{ behavior: "instant", behavior: "smooth" }])',
    ].join('\n')
    expect(checkerActs('capture.mjs', source)).toEqual([
      { kind: 'a box scrolled to a point', line: 1, held: false },
      { kind: 'a box scrolled into view', line: 2, held: false },
      { kind: 'a box scrolled to a point', line: 3, held: false },
      { kind: 'a scroll position set', line: 4, held: false },
      { kind: 'a scroll position set', line: 5, held: false },
      { kind: 'a box scrolled to a point', line: 6, held: false },
      { kind: 'a box scrolled into view', line: 7, held: false },
      { kind: 'a box scrolled to a point', line: 8, held: false },
    ])
  })

  it.each([
    '=', '+=', '-=', '*=', '**=', '/=', '%=', '<<=', '>>=', '>>>=', '&=', '^=', '|=', '&&=', '||=', '??=',
  ])('flags a scroll position written with %s', (operator) => {
    expect(scrollActs('capture.mjs', `el.scrollTop ${operator} 1`)).toEqual([
      { kind: 'a scroll position set', line: 1, held: false },
    ])
  })

  it.each([
    '++el.scrollTop',
    '--el.scrollTop',
    'el.scrollTop++',
    'el.scrollTop--',
    '(el.scrollTop) = 1',
    '++(el.scrollTop)',
    '[el.scrollTop] = values',
    '[el.scrollTop = 0] = values',
    '[...el.scrollTop] = values',
    '({ y: [el["scrollTop"]] } = point)',
    '({ ...el.scrollTop } = point)',
    'for (el.scrollTop in values) {}',
    'for (el.scrollTop of values) {}',
    'for ({ y: el.scrollTop } of values) {}',
  ])('flags a scroll position written in %s', (source) => {
    expect(scrollActs('capture.mjs', source)).toEqual([
      { kind: 'a scroll position set', line: 1, held: false },
    ])
  })

  it.each([
    'const position = el.scrollTop',
    'other = el.scrollTop',
    'el.scrollTop + 1',
    '+el.scrollTop',
    'const pair = [el.scrollTop]',
    'const point = { y: el.scrollTop }',
    '[top = el.scrollTop] = values',
    '({ [el.scrollTop]: top } = point)',
    'el.scrollTop.x = 1',
    'for (const y of el.scrollTop) {}',
  ])('ignores a scroll position read in %s', (source) => {
    expect(scrollActs('capture.mjs', source)).toEqual([])
  })
})

describe('the motion reader', () => {
  it('reads every motion property of the vocabulary, each under a rule of its own kind', () => {
    const vocabulary = [...MOTION_ONLY]
    const read = Object.keys(LISTS.motion)
    console.log(`motion properties in the vocabulary: ${vocabulary.length}; read by the motion reader: ${read.length}`)
    expect(read).toEqual(vocabulary)
    expect(MOTION.unread).toEqual([])
  })

  it('is red by name for a motion property it has no rule for', () => {
    expect(motionRead(['transition-duration', 'view-transition-name']).unread).toEqual([
      'the motion property view-transition-name (build/vocabulary.mjs MOTION) has no rule in the motion reader (check/motion.mjs MOTION_RULES)',
    ])
  })
})
