// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// The clean look, data-look="clean" (css/base.css, last block). Four halves of one promise:
//   nothing    with no attribute not one rule of it reaches any part, on any screen
//   nested     clean in retro and retro in clean, at any depth: each piece is what it is alone, value for value
//   contrast   words at 4.5:1; a field's line, the frame round a choice and the focus ring at 3:1, worked out from the
//              values on every ground they stand on, and red when one of those values is made weaker
//   states     hover, pressed, chosen, focus, off, open and error, a finger, less motion and forced colours
// The look is computed, not drawn (dist-cascade.mjs), from the folder and from the sheets one by one, since apps load
// both. What it looks like is for the pictures (build/look-shots.mjs).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { describe as group, expect, it as test, vi } from 'vitest'
import { contrast } from '../../../../design/derive.mjs'
import { LAYERS, toolsFile } from '../build/dist.mjs'
import { inPartsLayer } from '../build/css-lint.mjs'
import { SURFACES } from '../build/page.mjs'
import { discoverParts } from '../build/parts.mjs'
import { LOOKED, renderLookPage } from '../build/look-page.mjs'
import { pinStates, skinNames, tokensPath } from '../build/showroom.mjs'
import { toolsSheet } from '../build/tools-sheet.mjs'
import { readWebCss } from '../sdk/assets.mjs'
import { cascade, readSheet, splitTop } from './dist-cascade.mjs'

// Reading every value on every element is slow work on a busy machine, and how long it takes is not what is asked here.
vi.setConfig({ testTimeout: 30_000 })

const tokens = readFileSync(tokensPath, 'utf8')
const base = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const tools = readFileSync(join(import.meta.dirname, '..', 'css', 'tools.css'), 'utf8')
const parts = discoverParts()
// As in quiet.test.mjs: the walk over part counts runs on copies of the button, where these looks say nothing new.
const [describe, it] = process.env.BARKUI_IN_WALK ? [() => {}, () => {}] : [group, test]
if (process.env.BARKUI_IN_WALK) test('the look is read outside the walk', () => expect(base).toContain('[data-look="clean"]'))

const SHAPES = {
  folder: (sheet) => [tokens, LAYERS, readWebCss(), sheet, ...parts.map((p) => inPartsLayer(p.css))].join('\n'),
  'sheet by sheet': (sheet) => [readWebCss(), tokens, sheet, ...parts.map((p) => p.css)].join('\n'),
}
const SCREENS = { 'a mouse': {}, 'a finger': { pointer: 'coarse', hover: 'none' }, 'less motion': { 'prefers-reduced-motion': 'reduce' }, 'forced colours': { 'forced-colors': 'active' } }
const SCHEMES = ['light', 'dark']

/** The shorthands these sheets use, written out, so the last word on a colour is one property. */
function spell(sheet) {
  for (const rule of sheet.rules)
    rule.decls = rule.decls.flatMap((d) => {
      if (d.prop === 'background' && splitTop(d.value, ',').length === 1) return [d, { ...d, prop: 'background-color' }, { ...d, prop: 'background-image', value: 'none' }]
      if (d.prop === 'border') {
        const [width, , colour = 'currentcolor'] = splitTop(d.value, ' ')
        return [d, { ...d, prop: 'border-width', value: width }, { ...d, prop: 'border-color', value: colour }]
      }
      return [d]
    })
  return sheet
}
const looks = new Map()
const lookOf = (shape = 'folder', screen = 'a mouse', sheet = base) => {
  const key = `${shape}|${screen}|${sheet === base ? '' : sheet}`
  if (!looks.has(key)) looks.set(key, cascade(spell(readSheet(pinStates(SHAPES[shape](sheet)), SCREENS[screen]))))
  return looks.get(key)
}
const parser = new (new JSDOM('').window.DOMParser)()
const page = (body, html = '') => parser.parseFromString(`<!doctype html><html ${html}><body>${body}</body></html>`, 'text/html')
const each = (run) => { for (const shape of Object.keys(SHAPES)) for (const scheme of SCHEMES) run(shape, scheme, `${shape}, ${scheme}`) }

/** A length in pixels at a 16px root, through calc() and max(). */
const px = (value) => {
  const js = String(value).replace(/calc\(/g, '(').replace(/max\(/g, 'Math.max(').replace(/(\d*\.?\d+)rem/g, '($1*16)').replace(/(\d*\.?\d+)px/g, '($1)')
  if (!/^[\d\s().,*/+-]+$/.test(js.replaceAll('Math.max', ''))) throw new Error(`a length the test cannot read: ${value}`)
  return Function(`return ${js}`)()
}

/** A colour of the sheets as [r, g, b, alpha], channels 0 to 1; anything it does not know is an error, never a pass. */
function rgba(text) {
  if (text === 'transparent') return [0, 0, 0, 0]
  const mix = /^color-mix\(in srgb, (.+) ([\d.]+)%, (.+)\)$/.exec(text)
  if (mix) {
    const a = rgba(mix[1]), b = rgba(mix[3]), weight = Number(mix[2]) / 100
    if (a[3] !== 1 || b[3] !== 1) throw new Error('expected two opaque colours')
    return a.map((v, i) => v * weight + b[i] * (1 - weight))
  }
  const hex = /^#([0-9a-f]{6})$/i.exec(text)
  if (hex) return [...[0, 2, 4].map((i) => parseInt(hex[1].slice(i, i + 2), 16) / 255), 1]
  const m = /^hsl\(([\d.]+) ([\d.]+)% ([\d.]+)%(?: \/ ([\d.]+))?\)$/.exec(text ?? '')
  if (!m) throw new Error(`a colour the test cannot read: ${text}`)
  const [h, s, l] = [Number(m[1]), Number(m[2]) / 100, Number(m[3]) / 100]
  const a = s * Math.min(l, 1 - l)
  const at = (n) => { const k = (n + h / 30) % 12; return l - a * Math.max(-1, Math.min(k - 3, 9 - k, 1)) }
  return [at(0), at(8), at(4), m[4] === undefined ? 1 : Number(m[4])]
}
/** `top` painted on an opaque `ground`, in the whole steps a screen has. */
const on = (top, ground) => [...[0, 1, 2].map((i) => Math.round((top[i] * top[3] + ground[i] * (1 - top[3])) * 255) / 255), 1]
const ratio = (a, b) => contrast(a.slice(0, 3), b.slice(0, 3))

const ofTheLook = (rule) => rule.selector.includes('data-look') || Boolean(rule.scope?.from.some((s) => s.includes('data-look')))
/** The look's own rules alone, as a cascade: what of it reaches an element. */
const own = (screen) => {
  const sheet = readSheet(pinStates(base), SCREENS[screen])
  const rules = sheet.rules.filter(ofTheLook)
  return { rules, look: cascade({ ...sheet, rules }) }
}

describe('with no data-look', () => {
  it('not one rule of the look reaches any part, on any screen, and data-look="retro" alone is the same', () => {
    let read = 0
    const reached = []
    for (const screen of Object.keys(SCREENS)) {
      const { rules, look } = own(screen)
      expect(rules.length, screen).toBeGreaterThan(60)
      for (const part of parts) for (const html of ['', 'data-look="retro"', 'data-profile="quiet"', 'data-corner="smooth" data-skin="ember"']) {
        const doc = page(part.example, html)
        for (const el of [doc.documentElement, doc.body, ...doc.body.querySelectorAll('*')]) {
          read++
          for (const { rule } of look.matching(el)) reached.push(`${screen}, ${html || 'no attribute'}, ${part.name}: ${rule.selector}`)
        }
      }
    }
    expect(read).toBeGreaterThan(5000)
    expect(reached).toEqual([])
  })
  it('and with it every one of the six parts is reached, so the test above is not looking at nothing', () => {
    const { look } = own('a mouse')
    for (const name of LOOKED) {
      const doc = page(parts.find((p) => p.name === name).example, 'data-look="clean"')
      const hit = [...doc.body.querySelectorAll('[data-slot]')].filter((el) => look.matching(el).length)
      expect(hit.length, name).toBeGreaterThan(3)
    }
  })
  it('the rest of the sheet does not know of it: only the last block names it', () => {
    const at = base.indexOf('/* The clean look, data-look="clean"')
    expect(at).toBeGreaterThan(base.indexOf('@keyframes bark-spin'))
    expect(base.slice(0, at)).not.toMatch(/data-look|--bark-clean-/)
  })
})

/** Every value the sheets set on every element of `root`, but the look's own names. */
const valuesIn = (look, root) => [...root.querySelectorAll('*')].map((el) => Object.fromEntries(look.properties(el).filter((p) => !p.startsWith('--bark-clean-')).sort().map((p) => [p, look.colour(el, p)])))
const box = (looksIn, inner) => looksIn.reduceRight((html, name, i) => `<div data-look="${name}"${i === looksIn.length - 1 ? ' id="in"' : ''}>${html}</div>`, inner)

/** What a part is alone, in no look or in one clean root: read once, and held against every nest. */
const lone = new Map()
const aloneIn = (alone, shape, scheme, name, example) => {
  const key = [alone.join(), shape, scheme, name].join('|')
  if (!lone.has(key)) {
    const html = alone.length ? box(alone, example) : `<div id="in">${example}</div>`
    lone.set(key, valuesIn(lookOf(shape), page(html, `data-color-scheme="${scheme}"`).getElementById('in')))
  }
  return lone.get(key)
}

describe('nested', () => {
  // Alone, a piece stands in no look (retro is that) or in one clean root.
  const CASES = [
    [['clean', 'retro'], []],
    [['retro', 'clean'], ['clean']],
    [['clean', 'retro', 'clean'], ['clean']],
    [['retro', 'clean', 'retro'], []],
    [['clean', 'clean'], ['clean']],
    [['clean', 'retro', 'clean', 'retro'], []],
  ]
  for (const [nest, alone] of CASES)
    it(`${nest.join(' > ')}: the innermost piece is as it is alone, value for value`, () => {
      let read = 0
      each((shape, scheme, at) => {
        const look = lookOf(shape)
        for (const name of LOOKED) {
          const { example } = parts.find((p) => p.name === name)
          const got = valuesIn(look, page(box(nest, example), `data-color-scheme="${scheme}"`).getElementById('in'))
          const want = aloneIn(alone, shape, scheme, name, example)
          expect(got.length, `${at}, ${name}`).toBe(want.length)
          for (const [i, values] of got.entries()) {
            read += Object.keys(values).length
            expect(values, `${at}, ${name}, element ${i}`).toEqual(want[i])
          }
        }
      })
      expect(read).toBeGreaterThan(5000)
    })
  it('the two looks are two: no part of the six has the same values in both', () => {
    for (const name of LOOKED) {
      const { example } = parts.find((p) => p.name === name)
      const [a, b] = [box(['clean'], example), `<div id="in">${example}</div>`].map((html) => JSON.stringify(valuesIn(lookOf(), page(html, 'data-color-scheme="light"').getElementById('in'))))
      expect(a === b, name).toBe(false)
    }
  })
  it('a retro piece takes back the letters and the ground, and a clean one paints its own', () => {
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      const doc = page('<section id="a" data-look="retro"><section id="b" data-look="clean"></section></section>', `data-look="clean" data-color-scheme="${scheme}"`)
      const [a, b] = ['a', 'b'].map((id) => (prop) => look.colour(doc.getElementById(id), prop))
      expect(a('background-color'), at).toBe(a('--ui-background'))
      expect(a('color'), at).toBe(a('--ui-foreground'))
      expect([a('font-size'), a('line-height'), a('letter-spacing')], at).toEqual(['1rem', '1.5', 'normal'])
      expect(b('background-color'), at).toBe(b('--bark-clean-window'))
      expect(look.colour(doc.body, 'background-color'), at).toBe(look.colour(doc.body, '--bark-clean-desk'))
      // The letter size of <html> is every rem on the page.
      for (const prop of ['font-size', 'background-color']) expect(look.value(doc.documentElement, prop), at).toBeUndefined()
    })
  })
  it('no --ui-* name is changed on anything that holds another part', () => {
    const sheet = own('a mouse')
    const named = sheet.rules.filter((r) => r.decls.some((d) => /^--(ui-|bark-(?!clean-))/.test(d.prop)))
    expect(named.length).toBeGreaterThan(5)
    // What may set such a name: the box itself, never a root or a box of parts.
    for (const r of named) expect(r.selector).not.toMatch(/data-slot="(menu-content|popover-content|toolbar|segmented-control|field)"\]$/)
    const doc = page('<div id="r" data-look="clean"><div id="p" data-slot="popover-content"></div></div>', '')
    for (const id of ['r', 'p']) expect(sheet.look.properties(doc.getElementById(id)).filter((p) => /^--(ui-|bark-(?!clean-))/.test(p)), id).toEqual([])
  })
  it('a lone part may carry the attribute, and paints no ground round itself', () => {
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      const doc = page('<button id="it" data-slot="button" data-look="clean">Save</button><div data-look="clean"><button id="in" data-slot="button">Save</button></div><div data-look="clean"><button id="re" data-slot="button" data-look="retro">Save</button></div><button id="no" data-slot="button">Save</button>', `data-color-scheme="${scheme}"`)
      const read = (id) => ['background-color', 'border-color', 'color', 'height', 'clip-path', 'border-radius', 'font-size', 'padding-inline'].map((p) => look.colour(doc.getElementById(id), p))
      expect(read('it'), at).toEqual(read('in'))
      expect(read('re'), at).toEqual(read('no'))
      expect(read('it'), at).not.toEqual(read('no'))
    })
  })
})

describe('what somebody chose wins over the look', () => {
  const button = '<button id="it" data-slot="button" data-pin="focus-visible">Save</button>'
  const read = (html, body, shape) => {
    const doc = page(body, html)
    return (prop) => lookOf(shape).colour(doc.getElementById('it'), prop)
  }
  const read1 = (shape, body, html) => {
    const doc = page(body, html)
    return (id, prop) => lookOf(shape).colour(doc.getElementById(id), prop)
  }
  it('a data-corner on the same element, or nearer, keeps its cut and the ring inside it', () => {
    for (const shape of Object.keys(SHAPES)) {
      for (const get of [read('data-look="clean" data-corner="soft"', button, shape), read('data-look="clean"', `<div data-corner="round">${button}</div>`, shape), read('data-look="clean"', button.replace('id=', 'data-corner="stitch" id='), shape)]) {
        expect(get('clip-path'), shape).toMatch(/^polygon/)
        expect(get('outline'), shape).toBe('none')
        // One by one, a part's own background shorthand takes the stitches off, with a look and without.
        if (shape === 'folder') expect(get('background-image'), shape).toMatch(/linear-gradient/)
      }
      const plain = read('data-look="clean"', button, shape)
      expect(plain('clip-path'), shape).toBe('none')
      expect(plain('background-image'), shape).toBe('none')
      expect(px(plain('border-radius')), shape).toBe(6)
      // Farther out than the look, the corner is the page's, and the look is nearer.
      expect(read('data-corner="soft"', `<div data-look="clean">${button}</div>`, shape)('clip-path'), shape).toBe('none')
      expect(read('data-look="clean"', `<div data-corner="smooth">${button}</div>`, shape)('clip-path'), shape).toBe('none')
    }
  })
  it('a skin keeps its colours and takes the shape', () => {
    for (const shape of Object.keys(SHAPES)) for (const skin of skinNames(tokens)) {
      const onIt = read(`data-look="clean" data-skin="${skin}" data-color-scheme="light"`, button, shape)
      const inside = read('data-look="clean" data-color-scheme="light"', `<div data-skin="${skin}">${button}</div>`, shape)
      for (const get of [onIt, inside]) {
        expect(get('color'), skin).toBe(get('--ui-foreground'))
        expect(get('--bark-clean-solid'), skin).toBe(get('--ui-primary'))
        expect(px(get('height')), skin).toBe(28)
      }
      const over = read(`data-skin="${skin}" data-color-scheme="light"`, `<div data-look="clean">${button}</div>`, shape)
      expect(over('--bark-clean-lit') === over('--ui-ring-border'), skin).toBe(skin !== 'neutral')
    }
  })
  it('a surface keeps its colours, so words on an inverse one can be read, on a lone part too', () => {
    for (const shape of Object.keys(SHAPES)) for (const surface of SURFACES) for (const [html, body] of [
      ['data-look="clean" data-color-scheme="light"', `<div data-surface="${surface}">${button}</div>`],
      ['data-color-scheme="light"', `<div data-surface="${surface}">${button.replace('id=', 'data-look="clean" id=')}</div>`],
    ]) {
      const get = read(html, body, shape)
      expect(ratio(rgba(get('color')), rgba(get('--ui-background'))), `${shape}, ${surface}, ${body}`).toBeGreaterThanOrEqual(4.5)
    }
  })
  it('a lone field on a skin or a surface keeps the colours of its placeholder and its marked words', () => {
    let read = 0
    for (const shape of Object.keys(SHAPES)) for (const scheme of SCHEMES) for (const where of [...skinNames(tokens).map((s) => `data-skin="${s}"`), ...SURFACES.map((s) => `data-surface="${s}"`)]) for (const [on, round] of [[where, ''], ['', where]]) {
      const get = read1(shape, `<div ${round}><input id="it" data-slot="input" data-look="clean" ${on}></div><div ${round}><input id="no" data-slot="input" ${on}></div>`, `data-color-scheme="${scheme}"`)
      const at = `${shape}, ${scheme}, ${where}, ${on ? 'on it' : 'round it'}`
      for (const name of ['--ui-muted-foreground', '--bark-selected']) {
        expect(get('no', name), `${at}, ${name}`).toBeDefined()
        expect(get('it', name), `${at}, ${name}`).toBe(get('no', name))
        read++
      }
      for (const name of ['--bark-clean-faint', '--bark-clean-sel']) expect(get('it', name), `${at}, ${name}`).toBeDefined()
    }
    expect(read).toBeGreaterThan(100)
    // The cascade above reads no ::placeholder, so what those two read is asked of the sheet.
    const { rules } = own('a mouse')
    for (const [end, prop, name] of [['::placeholder', 'color', '--bark-clean-faint'], ['::selection', 'background-color', '--bark-clean-sel']]) {
      const said = rules.filter((r) => r.selector.endsWith(`[data-slot="input"])${end}`)).flatMap((r) => r.decls.filter((d) => d.prop === prop).map((d) => d.value))
      expect(said, end).toEqual([`var(${name})`])
    }
  })
  it('a clean piece on a surface stands on its ground, so the parts the look does not know can be read there', () => {
    for (const shape of Object.keys(SHAPES)) for (const scheme of SCHEMES) for (const surface of SURFACES) for (const more of ['', 'data-depth="1"']) {
      const get = read1(shape, `<div data-surface="${surface}" ${more}><section id="it" data-look="clean"></section></div>`, `data-color-scheme="${scheme}"`)
      const at = `${shape}, ${scheme}, ${surface}, ${more}`
      const ground = rgba(get('it', 'background-color'))
      expect(get('it', 'background-color'), at).toBe(get('it', '--ui-background'))
      for (const ink of ['--ui-foreground', '--ui-muted-foreground']) expect(ratio(rgba(get('it', ink)), ground), `${at}, ${ink}`).toBeGreaterThanOrEqual(4.5)
      expect(ratio(rgba(get('it', '--ui-ring-border')), ground), `${at}, the ring`).toBeGreaterThanOrEqual(3)
    }
  })
  it('a quiet piece of a clean page stays quiet', () => {
    const doc = page(`<div data-profile="quiet">${button}</div>`, 'data-look="clean"')
    expect(own('a mouse').look.matching(doc.getElementById('it'))).toEqual([])
  })
})

// ---------- contrast ----------
const PIN = { rest: '', hover: 'data-pin="hover"', press: 'data-pin="hover active"', focus: 'data-pin="focus-visible"' }
const button = (more = '') => (s) => `<button data-read data-slot="button" ${more} ${s}>Save</button>`
const bar = (slot, more = '') => (s) => `<span data-slot="toolbar"><span data-slot="toolbar-group"><button data-read data-slot="${slot}" ${more} ${s}>Bold</button></span></span>`
const choice = (more) => (s) => `<span data-slot="segmented-control"><span data-read data-slot="segmented-control-item" ${more} ${s}>Web</span></span>`
const row = (more = '') => (s) => `<div data-slot="menu-content"><span data-read data-slot="menu-item" ${more} ${s}>Rename</span></div>`
const field = (more = '') => (s) => `<input data-read data-slot="input" ${more} ${s} value="Words">`
const ALL = Object.keys(PIN)
/** What is read, of what, in which states. words: the ink on its own fill. edge: a line against the ground it stands
    on. frame: a line against the ground and its own fill. ring: the focus ring against what it is drawn on. */
const READ = [
  ['button', button(), ALL, 'words'],
  ['button, main', button('data-variant="solid"'), ALL, 'words'],
  ['button, ghost', button('data-variant="ghost"'), ALL, 'words'],
  ['button, danger', button('data-variant="destructive"'), ALL, 'words'],
  ['menu trigger', (s) => `<button data-read data-slot="menu-trigger" ${s}>More</button>`, ALL, 'words'],
  ['menu trigger, open', (s) => `<button data-read data-slot="menu-trigger" data-open ${s}>More</button>`, ALL, 'words'],
  ['menu trigger, danger', (s) => `<button data-read data-slot="menu-trigger" data-variant="destructive" ${s}>More</button>`, ALL, 'words'],
  ['popover trigger', (s) => `<button data-read data-slot="popover-trigger" ${s}>More</button>`, ALL, 'words'],
  ['popover close', (s) => `<button data-read data-slot="popover-close" aria-label="Close" ${s}><svg></svg></button>`, ALL, 'words'],
  ['choice, not chosen', choice('data-unchecked'), ALL, 'words'],
  ['choice, chosen', choice('data-checked'), ALL, 'words'],
  ['choice, read-only', choice('data-unchecked data-readonly'), ALL, 'words'],
  ['format, off', bar('toggle'), ALL, 'words'],
  ['format, on', bar('toggle', 'data-pressed'), ALL, 'words'],
  ['format button', bar('toolbar-button'), ALL, 'words'],
  ['format link', bar('toolbar-link'), ALL, 'words'],
  ['field', field(), ALL, 'words'],
  ['field, read-only', field('data-readonly'), ALL, 'words'],
  ['field, wrong', field('data-invalid'), ALL, 'words'],
  ['label', () => '<span data-read data-slot="field-label">Title</span>', ['rest'], 'words'],
  ['hint', () => '<span data-read data-slot="field-description">Shown</span>', ['rest'], 'words'],
  ['error', () => '<span data-read data-slot="field-error">Wrong</span>', ['rest'], 'words'],
  ['menu row', row(), ALL, 'words'],
  ['menu row, under the hand', row('data-highlighted'), ALL, 'words'],
  ['menu row, danger', row('data-destructive'), ALL, 'words'],
  ['menu row, danger, under the hand', row('data-destructive data-highlighted'), ALL, 'words'],
  ['menu group', () => '<div data-slot="menu-content"><span data-read data-slot="menu-group-label">Set up</span></div>', ['rest'], 'words'],
  ['popover hint', () => '<div data-slot="popover-content"><span data-read data-slot="popover-description">Words</span></div>', ['rest'], 'words'],
  ['placeholder', field(), ['rest', 'hover'], 'words', '--bark-clean-faint'],
  ['field', field(), ['rest', 'hover'], 'edge'],
  ['field, read-only', field('data-readonly'), ['rest', 'hover'], 'edge'],
  ['field, wrong', field('data-invalid'), ALL, 'edge'],
  ['field, wrong and off', field('data-invalid data-disabled'), ['rest', 'hover'], 'edge'],
  ['choice, chosen', choice('data-checked'), ALL, 'frame'],
  ['format, on', bar('toggle', 'data-pressed'), ALL, 'frame'],
  ['button', button(), ['focus'], 'ring'],
  ['button, main', button('data-variant="solid"'), ['focus'], 'ring'],
  ['menu trigger', (s) => `<button data-read data-slot="menu-trigger" ${s}>More</button>`, ['focus'], 'ring'],
  ['popover close', (s) => `<button data-read data-slot="popover-close" aria-label="Close" ${s}><svg></svg></button>`, ['focus'], 'ring'],
  ['choice, chosen', choice('data-checked'), ['focus'], 'ring'],
  ['format, on', bar('toggle', 'data-pressed'), ['focus'], 'ring'],
  ['field', field(), ['focus'], 'ring'],
  ['field, wrong', field('data-invalid'), ['focus'], 'ring'],
  ['menu row, under the hand', row('data-highlighted'), ['focus'], 'ring'],
  ['menu row, pressed', () => row()('data-pin="focus-visible hover active"'), ['focus'], 'ring'],
]
const FLOOR = { words: 4.5, edge: 3, frame: 3, ring: 3 }
const GROUNDS = ['--bark-clean-desk', '--bark-clean-window', '--bark-clean-pane', '--bark-clean-menu']
const CASES = READ.flatMap(([name, html, states, kind, ink]) => states.map((state) => ({ name: `${name}, ${state}`, html: html(PIN[state]), kind, ink })))

/** Every case under one root, as { name, kind, ground, got }. A row, and all else on a menu, stands on the menu alone. */
function measure(look, html) {
  const doc = page(`<main id="root">${CASES.map((c, i) => `<div data-case="${i}">${c.html}</div>`).join('')}</main>`, html)
  const found = []
  for (const [i, c] of CASES.entries()) {
    const el = doc.querySelector(`[data-case="${i}"] [data-read]`)
    const get = (prop) => look.colour(el, prop)
    const layer = el.closest('[data-slot="menu-content"], [data-slot="popover-content"]')
    const grounds = layer ? [look.colour(layer, 'background-color')] : [...new Set(GROUNDS.map(get))]
    const track = el.closest('[data-slot="segmented-control"], [data-slot="toolbar-group"]')
    for (const text of grounds) {
      const behind = rgba(text)
      if (behind[3] !== 1) throw new Error(`${c.name}: a ground that is seen through, ${text}`)
      // A choice and a tool that stays on lie on their group's track, and that on the ground.
      const ground = track ? on(rgba(look.colour(track, 'background-color') ?? 'transparent'), behind) : behind
      const fill = on(rgba(get('background-color') ?? 'transparent'), ground)
      const line = () => rgba(get('border-color'))
      const got = {
        words: () => ratio(rgba(get(c.ink ?? 'color')), fill),
        edge: () => ratio(on(line(), fill), ground),
        frame: () => Math.min(ratio(on(line(), fill), ground), ratio(on(line(), fill), fill)),
        // Outside the box the ring lies on the ground, with the ground between; inside a row it lies on the row's fill.
        ring: () => {
          const ring = /^2px solid (.+)$/.exec(get('outline') ?? '')
          if (!ring) throw new Error(`${c.name}: no ring, ${get('outline')}`)
          return ratio(rgba(ring[1]), px(get('outline-offset')) < 0 ? fill : ground)
        },
      }[c.kind]()
      found.push({ name: c.name, kind: c.kind, ground: text, got })
    }
  }
  return found
}
const under = (found) => found.filter((f) => !(f.got >= FLOOR[f.kind])).map((f) => `${f.kind}: ${f.name} on ${f.ground}: ${f.got.toFixed(2)}:1, under ${FLOOR[f.kind]}`)

describe('contrast', () => {
  it('the focus ring clears the chosen neighbour and stands at 3:1 on the track and its fills', () => {
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      const found = []
      for (const [name, part, neighbour] of [
        ['choice', choice('data-unchecked'), choice('data-checked')],
        ['chosen choice', choice('data-checked'), choice('data-unchecked')],
        ['pressed toggle', bar('toggle', 'data-pressed'), bar('toggle')],
        ['format', bar('toggle'), bar('toggle', 'data-pressed')],
        ['format button', bar('toolbar-button'), bar('toggle', 'data-pressed')],
        ['format link', bar('toolbar-link'), bar('toggle', 'data-pressed')],
      ]) for (const state of ['', 'hover', 'hover active']) {
        const pair = part(`data-pin="focus-visible ${state}"`) + neighbour(state ? PIN.rest : PIN.hover)
        const doc = page(pair, `data-look="clean" data-color-scheme="${scheme}"`)
        const [el, next] = doc.querySelectorAll('[data-read]')
        const group = el.parentElement
        group.appendChild(next)
        const ring = rgba(/^2px solid (.+)$/.exec(look.colour(el, 'outline'))[1])
        const offset = px(look.colour(el, 'outline-offset'))
        expect(offset, `${at}, ${name}`).toBe(-4)
        expect(offset + 2, `${at}, ${name}`).toBeLessThan(-px(look.value(el, 'border-width')))
        for (const prop of GROUNDS) {
          const ground = look.colour(group, prop)
          const track = on(rgba(look.colour(group, 'background-color')), rgba(ground))
          const fill = (item) => on(rgba(look.colour(item, 'background-color')), track)
          const paints = { track, own: fill(el), neighbour: fill(next) }
          for (const [where, paint] of Object.entries(paints))
            found.push({ name: `${name}, ${state || 'rest'}, ${where}`, kind: 'ring', ground, got: ratio(on(ring, paint), paint) })
        }
      }
      expect(found.length, at).toBeGreaterThan(0)
      expect(under(found), at).toEqual([])
    })
  })
  const sample = readFileSync(join(import.meta.dirname, '..', 'build', 'look-page.css'), 'utf8')
  function onEachGround(check) {
    let count = 0
    each((shape, scheme, at) => {
      const look = lookOf(shape, 'a mouse', base + '\n' + sample)
      const doc = parser.parseFromString(renderLookPage('clean'), 'text/html')
      doc.documentElement.dataset.colorScheme = scheme
      doc.querySelector('.lp-side a:not([aria-current])').dataset.pin = 'hover'
      for (const prop of GROUNDS) {
        const ground = rgba(look.colour(doc.body, prop))
        const read = (selector) => {
          const el = doc.querySelector(selector)
          const get = (p) => look.colour(el, p)
          const fill = on(rgba(get('background-color') ?? 'transparent'), ground)
          const edge = on(rgba(get('border-color') ?? 'transparent'), fill)
          return { fill: ratio(fill, ground), words: ratio(rgba(get('color')), fill), edge: ratio(edge, ground), inside: ratio(edge, fill) }
        }
        check(read, `${at}, ${prop}`)
        count++
      }
    })
    expect(count).toBeGreaterThan(0)
  }
  it('the chosen row stands out more than hover and keeps its words clear', () => {
    onEachGround((read, at) => {
      const chosen = read('.lp-side a[aria-current]')
      expect(chosen.fill, at).toBeGreaterThanOrEqual(1.35)
      expect(chosen.fill, at).toBeLessThanOrEqual(1.6)
      expect(chosen.words, at).toBeGreaterThanOrEqual(4.5)
      const hover = read('.lp-side a[data-pin]').fill
      expect(read('.lp-side a:not([aria-current], [data-pin])').fill, at).toBe(1)
      expect(hover, at).toBeGreaterThanOrEqual(1.05)
      expect(hover, at).toBeLessThan(chosen.fill - 0.15)
    })
  })
  it('an empty read-only field has a hint at 4.5:1, quieter than its words on every ground', () => {
    const skins = skinNames(tokens)
    for (const list of [GROUNDS, skins, SURFACES, SCHEMES, Object.keys(SHAPES)]) expect(list.length).toBeGreaterThan(0)
    const failures = []
    each((shape, scheme, at) => {
      // Resolve ::placeholder on its input, keeping its colour separate from the written value.
      const sheet = spell(readSheet(SHAPES[shape](base)))
      for (const rule of sheet.rules) if (rule.selector.endsWith('::placeholder')) {
        rule.selector = rule.selector.slice(0, -'::placeholder'.length)
        rule.decls = rule.decls.map((d) => ({ ...d, prop: 'placeholder-' + d.prop }))
      }
      const look = cascade(sheet)
      const check = (attrs, grounds) => {
        const doc = page('<input data-slot="input" data-readonly placeholder="Hint">', `data-look="clean" data-color-scheme="${scheme}" ${attrs}`)
        const get = (prop) => rgba(look.colour(doc.querySelector('input'), prop))
        for (const ground of grounds) {
          const fill = on(get('background-color'), get(ground))
          const hint = ratio(get('placeholder-color'), fill)
          const words = ratio(get('color'), fill)
          if (!(hint >= 4.5 && hint < words)) failures.push(`${at}, ${attrs || ground}: hint ${hint.toFixed(4)}, words ${words.toFixed(4)}`)
        }
      }
      check('', [...GROUNDS, '--bark-clean-well'])
      for (const skin of skins) for (const surface of SURFACES)
        check(`data-skin="${skin}" data-surface="${surface}"`, ['--ui-background'])
    })
    expect(failures).toEqual([])
  })
  function onNamedGrounds(check) {
    let count = 0
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      for (const skin of skinNames(tokens)) for (const surface of SURFACES) {
        const attrs = `data-look="clean" data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`
        const read = (state) => {
          const el = page(`<input data-slot="input" ${state}>`, attrs).querySelector('input')
          const get = (prop) => look.colour(el, prop)
          const ground = rgba(get('--ui-background'))
          const fill = on(rgba(get('background-color')), ground)
          return { ground, fill, edge: on(rgba(get('border-color')), fill), get }
        }
        check(read, `${at}, ${skin}, ${surface}`)
        count++
      }
    })
    expect(count).toBeGreaterThan(0)
  }
  it('on named grounds a read-only field has a different fill from an editable one', () => {
    onNamedGrounds((read, at) => {
      expect(ratio(read('data-readonly').fill, read('').fill), at).toBeGreaterThan(1.05)
    })
  })
  it('on named grounds an empty field that is off is visible and loses the read-only edge', () => {
    onNamedGrounds((read, at) => {
      const off = read('data-disabled'), still = read('data-readonly')
      expect(ratio(off.fill, off.ground), at).toBeGreaterThan(1.05)
      expect(off.edge, at).toEqual(off.fill)
      expect(ratio(still.edge, still.fill), at).toBeGreaterThanOrEqual(3)
    })
  })
  it('on named grounds a field that is off and wrong keeps its error edge at 3:1', () => {
    onNamedGrounds((read, at) => {
      const { ground, fill, edge, get } = read('data-disabled data-invalid')
      expect(get('border-color'), at).toBe(get('--bark-danger-text'))
      for (const side of [ground, fill]) expect(ratio(edge, side), at).toBeGreaterThanOrEqual(3)
    })
  })
  it('a read-only field has a fill, a quieter edge than an editable field and more ink than one that is off', () => {
    onEachGround((read, at) => {
      const open = read('#lp-title'), still = read('#lp-revision'), off = read('#lp-kind')
      expect(still.fill, at).toBeGreaterThanOrEqual(1.12)
      expect(still.fill, at).toBeLessThanOrEqual(1.25)
      expect(still.words, at).toBeGreaterThanOrEqual(4.5)
      expect(still.edge, at).toBeGreaterThanOrEqual(3)
      expect(still.edge, at).toBeLessThan(open.edge)
      expect(still.inside, at).toBeLessThan(open.inside * 0.85)
      expect(off.fill, at).toBeLessThanOrEqual(still.fill)
      for (const key of ['edge', 'words']) expect(off[key], at).toBeLessThan(still[key])
    })
  })
  it('a field that is off has a flat fill, no visible edge and readable words', () => {
    onEachGround((read, at) => {
      const off = read('#lp-kind')
      expect(off.fill, at).toBeGreaterThanOrEqual(1.1)
      expect(off.fill, at).toBeLessThanOrEqual(1.25)
      expect(off.inside, at).toBe(1)
      expect(off.words, at).toBeGreaterThanOrEqual(3)
    })
  })
  it('ordinary buttons and both triggers have a clear edge weaker than the field edge', () => {
    onEachGround((read, at) => {
      const field = read('#lp-title')
      for (const slot of ['button', 'menu-trigger', 'popover-trigger']) {
        const { edge } = read(`.lp-bar [data-slot="${slot}"]:not([data-variant])`)
        expect(edge, `${at}, ${slot}`).toBeGreaterThanOrEqual(3)
        expect(edge, `${at}, ${slot}`).toBeLessThan(field.edge * 0.85)
      }
    })
  })
  it("reads at 4.5:1 and marks at 3:1 on every ground of the look, in light and dark", () => {
    each((shape, scheme, at) => {
      const found = measure(lookOf(shape), `data-look="clean" data-color-scheme="${scheme}"`)
      expect(found.length, at).toBeGreaterThan(CASES.length * 2)
      const lowest = Object.keys(FLOOR).map((kind) => {
        const of = found.filter((f) => f.kind === kind)
        expect(of.length, `${at}, ${kind}`).toBeGreaterThan(5)
        const least = of.reduce((a, b) => (b.got < a.got ? b : a))
        return `${kind} ${least.got.toFixed(2)}:1 (${least.name}, on ${least.ground})`
      })
      if (shape === 'folder') console.log(`the clean look, ${scheme}: ${found.length} read; lowest ${lowest.join('; ')}`)
      expect(under(found), at).toEqual([])
    })
  })
  it('and in every skin on every surface, where the look gives the shape alone', () => {
    const skins = skinNames(tokens)
    let read = 0
    for (const skin of skins) for (const surface of SURFACES) for (const scheme of SCHEMES) {
      const found = measure(lookOf(), `data-look="clean" data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`)
      read += found.length
      expect(under(found), `${skin}, ${surface}, ${scheme}`).toEqual([])
    }
    expect(read).toBe(skins.length * SURFACES.length * 2 * CASES.length)
  }, 60_000)
  // Each of the values a reading rests on, made a little weaker in both schemes: the reading of that kind must fall.
  const WEAKER = {
    '--bark-clean-ink': ['light-dark(#0a0a0a, #ededef)', 'light-dark(#808080, #7c7c7e)', 'words'],
    '--bark-clean-soft': ['light-dark(#606060, #a8a8aa)', 'light-dark(#747474, #868688)', 'words'],
    '--bark-clean-faint': ['light-dark(#6b6b6b, #949496)', 'light-dark(#7c7c7c, #7e7e80)', 'words'],
    '--bark-clean-danger': ['light-dark(#b42222, #ff9a9a)', 'light-dark(#cc3a3a, #d06a6a)', 'words'],
    '--bark-clean-solid-ink': ['light-dark(#ffffff, #0a0a0a)', 'light-dark(#8a8a8a, #6a6a6a)', 'words'],
    '--bark-clean-line': ['light-dark(#727272, #909092)', 'light-dark(#929292, #6c6c6e)', 'edge'],
    '--bark-clean-mark': ['light-dark(#666666, #b0b0b2)', 'light-dark(#828282, #868688)', 'frame'],
    '--bark-clean-lit': ['light-dark(#9c5400, #ffdca8)', 'light-dark(#d88a30, #6a5a40)', 'ring'],
  }
  for (const [name, [now, weak, kind]] of Object.entries(WEAKER))
    it(`is red when ${name} is made weaker`, () => {
      const line = `${name}: ${now};`
      expect(base.split(line).length, `${name} stands once in the sheet as ${now}`).toBe(2)
      const planted = base.replace(line, `${name}: ${weak};`)
      for (const scheme of SCHEMES) expect(under(measure(lookOf('folder', 'a mouse', planted), `data-look="clean" data-color-scheme="${scheme}"`)).filter((f) => f.startsWith(kind)).length, scheme).toBeGreaterThan(0)
    })
})

describe('sizes, states and movement', () => {
  const get = (body, { shape = 'folder', screen, html = '' } = {}) => {
    const doc = page(body, `data-look="clean" data-color-scheme="light" ${html}`)
    return (prop) => lookOf(shape, screen).colour(doc.querySelector('[data-read]') ?? doc.getElementById('it'), prop)
  }
  const HIGH = [
    ['button', button(''), 'height', 28], ['small button', button('data-size="sm"'), 'height', 24], ['main action', button('data-size="lg"'), 'height', 36],
    ['menu trigger', (s) => `<button data-read data-slot="menu-trigger" ${s}>More</button>`, 'height', 28],
    ['popover trigger', (s) => `<button data-read data-slot="popover-trigger" ${s}>More</button>`, 'height', 28],
    ['popover close', (s) => `<button data-read data-slot="popover-close" aria-label="Close" ${s}><svg></svg></button>`, 'height', 28],
    ['popover close, across', (s) => `<button data-read data-slot="popover-close" aria-label="Close" ${s}><svg></svg></button>`, 'width', 28],
    ['choice', choice('data-checked'), 'height', 28], ['format toggle', bar('toggle'), 'height', 28], ['format button', bar('toolbar-button'), 'height', 28], ['format link', bar('toolbar-link'), 'height', 28],
    ['field', field(), 'height', 28], ['menu row', row(), 'min-height', 28],
  ]
  it('a control is 28px for a pointer, and 44 for a finger; only the kind of pointer decides', () => {
    for (const shape of Object.keys(SHAPES)) for (const [name, html, prop, high] of HIGH) {
      expect(px(get(html(''), { shape })(prop)), `${shape}, ${name}`).toBe(high)
      expect(px(get(html(''), { shape, screen: 'a finger' })(prop)), `${shape}, ${name}, a finger`).toBe(44)
    }
    expect(px(get(field()(''), { screen: 'a finger' })('font-size'))).toBe(16)
    expect(px(get(button('')(''))('font-size'))).toBe(13)
    expect(base.slice(base.indexOf('/* The clean look'))).not.toMatch(/\((min|max)-width/)
  })
  it('light under the pointer is there at once, and only size, the ring and what closes take time', () => {
    for (const shape of Object.keys(SHAPES)) for (const [name, html] of HIGH) for (const pin of Object.values(PIN)) {
      const moves = get(html(pin), { shape })('transition') ?? 'none'
      if (moves !== 'none') for (const move of splitTop(moves)) expect(move, `${shape}, ${name}`).toMatch(/^(scale|outline-color|outline-offset) /)
    }
  })
  it('gives under the finger and comes back slower, but not when it is off or waits', () => {
    for (const shape of Object.keys(SHAPES)) for (const [name, html] of HIGH.filter(([n]) => !/field/.test(n))) {
      const [rest, press, off] = ['', PIN.press, `${PIN.press} data-disabled`].map((s) => get(html(s), { shape }))
      const time = (g) => Number(/^scale (\d+)ms linear\(/.exec(g('transition'))[1])
      expect(rest('scale'), name).toBeUndefined()
      expect(press('scale'), name).toBe(name === 'menu row' ? '0.985' : '0.97')
      expect(time(press), name).toBeLessThan(time(rest))
      expect(off('scale'), name).toBeUndefined()
    }
    expect(get(button('data-pending')(PIN.press))('scale')).toBeUndefined()
  })
  it('a menu and a popover are there at once and close in 100 ms', () => {
    for (const shape of Object.keys(SHAPES)) for (const slot of ['menu-content', 'popover-content']) {
      const open = get(`<div data-read data-slot="${slot}" data-open></div>`, { shape })
      expect([open('opacity'), open('transition')], slot).toEqual([undefined, undefined])
      const shut = get(`<div data-read data-slot="${slot}" data-ending-style></div>`, { shape })
      expect([shut('opacity'), shut('transition')], slot).toEqual(['0', 'opacity 100ms linear'])
      expect(open('box-shadow'), slot).toMatch(/^0 0 0 1px .+, 0 2px 6px .+, 0 1\.25rem 2\.5rem -0\.5rem /)
    }
  })
  it('with less motion nothing changes size or travels: the ring and what closes fade, and no more', () => {
    const screen = 'less motion'
    for (const shape of Object.keys(SHAPES)) {
      expect(get(button('')(PIN.press), { shape, screen })('scale')).toBe('none')
      const ring = get(button('')(PIN.focus), { shape, screen })
      expect([ring('transition-property'), ring('transition-duration')]).toEqual(['outline-color', '120ms'])
      expect(get(button('')(''), { shape, screen })('transition-duration')).toBe('0.01ms')
      for (const slot of ['menu-content', 'popover-content']) expect(get(`<div data-read data-slot="${slot}" data-ending-style></div>`, { shape, screen })('transition-duration')).toBe('100ms')
      // A retro piece keeps the sheet's own answer.
      const doc = page(`<div data-look="retro">${button('')(PIN.focus)}</div>`, 'data-look="clean"')
      expect(lookOf(shape, screen).value(doc.querySelector('[data-read]'), 'transition-duration')).toBe('0.01ms')
    }
  })
  it('off is paler words with a fill for fields and choices; open stays lit; an error is in the words, the line and the caret', () => {
    for (const shape of Object.keys(SHAPES)) {
      for (const [name, html] of HIGH) {
        const off = get(html(`data-disabled ${PIN.hover}`), { shape })
        // A field's words and the chosen answer can still be read.
        expect(off('color') ?? off('--bark-input-fg'), name).toBe(off(/^(field|choice)$/.test(name) ? '--bark-clean-faint' : '--bark-clean-off'))
        expect(off('opacity') ?? '1', name).toBe('1')
        if (name === 'field') expect(off('background-color'), name).toBe(off('--bark-clean-track'))
        else if (name !== 'choice') expect(off('background-color') ?? 'transparent', name).toBe('transparent')
      }
      const open = get('<button data-read data-slot="menu-trigger" data-open>More</button>', { shape })
      expect(open('background-color')).toBe(open('--bark-clean-on'))
      const wrong = get(field('data-invalid')(PIN.focus), { shape })
      for (const prop of ['border-color', 'caret-color']) expect(wrong(prop), prop).toBe(wrong('--bark-clean-danger'))
      const wrongOff = get(field('data-invalid data-disabled')(''), { shape })
      expect(wrongOff('border-color'), shape).toBe(wrongOff('--bark-clean-danger'))
      expect(wrongOff('background-color'), shape).toBe(wrongOff('--bark-clean-track'))
      const chosenOff = get(choice('data-checked')('data-disabled'), { shape })
      expect(chosenOff('border-color')).toBe(chosenOff('--bark-clean-mark'))
    }
  })
  it('what can be pressed is in full ink and what is off is not, and a button has an edge that is seen', () => {
    for (const shape of Object.keys(SHAPES)) for (const scheme of SCHEMES) {
      const of = (html) => {
        const doc = page(html, `data-look="clean" data-color-scheme="${scheme}"`)
        return (prop) => lookOf(shape).colour(doc.querySelector('[data-read]'), prop)
      }
      for (const [name, html] of [['choice', choice('data-unchecked')], ['toggle', bar('toggle')], ['button', bar('toolbar-button')], ['link', bar('toolbar-link')]]) {
        const [can, off] = [of(html('')), of(html('data-disabled'))]
        expect(can('color'), `${shape}, ${scheme}, ${name}`).toBe(can('--bark-clean-ink'))
        const ground = rgba(can('--bark-clean-window'))
        expect(ratio(rgba(can('color')), ground) / ratio(rgba(off('color')), ground), `${shape}, ${scheme}, ${name}`).toBeGreaterThan(3.5)
      }
      // A heading in a menu is never taken for a row that is off.
      const [label, off] = [of('<div data-slot="menu-content"><span data-read data-slot="menu-group-label">Run it</span></div>'), of(row()('data-disabled'))]
      const menu = rgba(label('--bark-clean-menu'))
      expect(ratio(rgba(label('color')), menu) / ratio(rgba(off('color')), menu), `${shape}, ${scheme}, heading`).toBeGreaterThan(1.8)
      for (const html of [button(), button('data-variant="destructive"'), (s) => `<button data-read data-slot="menu-trigger" ${s}>More</button>`, (s) => `<button data-read data-slot="popover-trigger" ${s}>More</button>`]) {
        const it = of(html(''))
        const window = rgba(it('--bark-clean-window'))
        expect(ratio(on(rgba(it('border-color')), window), window), `${shape}, ${scheme}, ${html('')}`).toBeGreaterThanOrEqual(3)
      }
    }
  })
  it('a choice and tools that stay on share a track, tools that only do things have none, and read-only words are softer', () => {
    for (const shape of Object.keys(SHAPES)) for (const screen of ['a mouse', 'a finger']) {
      const at = `${shape}, ${screen}`
      const one = get('<span data-read data-slot="segmented-control"></span>', { shape, screen })
      const tools = (slot) => get(`<span data-slot="toolbar"><span data-read data-slot="toolbar-group"><button data-slot="${slot}">Bold</button></span></span>`, { shape, screen })
      for (const it of [one, tools('toggle')]) {
        expect(it('background-color'), at).toBe(it('--bark-clean-track'))
        expect(rgba(it('background-color'))[3], at).toBeGreaterThan(0)
        expect(px(it('border-radius')), at).toBe(6)
      }
      expect(tools('toolbar-button')('background-color') ?? 'transparent', at).toBe('transparent')
      for (const html of [choice('data-checked'), bar('toggle', 'data-pressed')]) {
        const it = get(html(''), { shape, screen })
        expect(it('background-color'), at).toBe(it('--bark-clean-chosen'))
      }
      const still = get(choice('data-unchecked data-readonly')(PIN.hover), { shape, screen })
      expect(still('color'), at).toBe(still('--bark-clean-soft'))
    }
  })
  it('menu words sit 1.5px lower in the row while the tick stays in the middle', () => {
    for (const shape of Object.keys(SHAPES)) for (const screen of ['a mouse', 'a finger']) {
      const look = lookOf(shape, screen)
      for (const slot of ['menu-item', 'menu-checkbox-item', 'menu-radio-item', 'menu-trigger']) {
        const mark = slot.includes('checkbox') || slot.includes('radio') ? '<span data-slot="menu-item-indicator"></span>' : ''
        const doc = page(`<div data-slot="menu-content"><div data-read data-slot="${slot}">${mark}Set up Cloud</div></div>`, 'data-look="clean"')
        const el = doc.querySelector('[data-read]')
        const at = `${shape}, ${screen}, ${slot}`
        const length = (node, prop) => px(look.value(node, prop) ?? '0')
        const shift = (length(el, 'padding-block-start') - length(el, 'padding-block-end')) / 2
        expect(look.value(el, 'align-items'), at).toBe('center')
        expect(shift, at).toBe(1.5)
        if (mark) expect(shift - length(el.firstElementChild, 'margin-block-end') / 2, at).toBe(0)
      }
    }
  })
  it("the popover's cross stands level with the title's first line, for a pointer and for a finger", () => {
    const cross = '<button data-read data-slot="popover-close" data-popover-corner aria-label="Close"><svg></svg></button>'
    for (const shape of Object.keys(SHAPES)) for (const [screen, high, inset] of [['a mouse', 28, 12], ['a finger', 44, 4]]) {
      const it = get(cross, { shape, screen })
      expect([it('height'), it('inset-block-start'), it('inset-inline-end')].map(px), `${shape}, ${screen}`).toEqual([high, inset, inset])
    }
  })
  it('forced colours fill what is chosen and what is under the hand, grey what is off, and draw the ring', () => {
    const screen = 'forced colours'
    for (const shape of Object.keys(SHAPES)) {
      for (const html of [choice('data-checked'), bar('toggle', 'data-pressed'), row('data-highlighted'), row('data-destructive data-highlighted')]) for (const pin of ['', PIN.hover, PIN.press]) {
        const it = get(html(pin), { shape, screen })
        expect([it('background-color'), it('color')], `${shape}, ${html(pin)}`).toEqual(['Highlight', 'HighlightText'])
      }
      for (const kind of ['menu-item', 'menu-checkbox-item', 'menu-radio-item']) {
        const shortcut = (more) => get(`<div data-slot="menu-content"><span data-slot="${kind}" ${more}>Rename<span data-read data-slot="menu-shortcut">F2</span></span></div>`, { shape, screen })('color')
        expect(shortcut('data-highlighted'), `${shape}, ${kind}`).toBe('HighlightText')
        expect(shortcut(''), `${shape}, ${kind}`).not.toBe('HighlightText')
      }
      for (const part of [choice('data-checked'), bar('toggle', 'data-pressed')]) {
        const focused = get(part(PIN.focus), { shape, screen })
        expect([focused('background-color'), focused('outline-color')], shape).toEqual(['Highlight', 'HighlightText'])
      }
      const off = get(choice('data-checked')('data-disabled'), { shape, screen })
      expect(['border-color', 'background-color', 'color'].map(off), shape).toEqual(['GrayText', 'Canvas', 'GrayText'])
      for (const html of [choice('data-unchecked'), bar('toggle'), row()]) expect(get(html(''), { shape, screen })('background-color')).not.toBe('Highlight')
      expect(get(choice('data-unchecked')(''), { shape, screen })('border-color')).toBe('Canvas')
      for (const html of [button(), bar('toggle'), row(), field(), choice('data-unchecked')]) {
        expect(get(html('data-disabled'), { shape, screen })('color'), html('')).toBe('GrayText')
        // At rest an unseen outline would be drawn, so there is none.
        expect(get(html(''), { shape, screen })('outline') ?? 'none', html('')).toBe('none')
        expect(get(html(PIN.focus), { shape, screen })('outline-color'), html('')).toMatch(/^Highlight(Text)?$/)
      }
    }
  })
  it('in the sheet for tools it stays in the tools, and never names the page', () => {
    const css = toolsSheet([[base, null]])
    expect(css).toContain('data-look')
    expect(css).not.toMatch(/\bhtml\b|\bbody\b/)
    const look = cascade(readSheet(css))
    const doc = page(`<main>${button()('')}</main><div data-barkui data-look="clean">${button()('id="in"')}</div>`, 'data-look="clean"')
    expect([...doc.querySelectorAll('html, body, main, main *')].flatMap((el) => look.matching(el).map((m) => m.rule.selector))).toEqual([])
    expect(px(look.value(doc.getElementById('in'), '--bark-button-height'))).toBe(28)
  })
  it('in the sheet for tools, forced colours never paint words in the colour of their own fill', () => {
    const look = cascade(spell(readSheet(pinStates(toolsSheet([[base, null], [tools, 'tools']])), SCREENS['forced colours'])))
    const cases = [choice('data-checked data-disabled'), bar('toggle', 'data-pressed data-disabled'), choice('data-checked'), bar('toggle', 'data-pressed'), row('data-highlighted'), row('data-destructive data-highlighted')]
    for (const html of cases) for (const pin of ['', PIN.hover, PIN.press]) {
      const doc = page(`<div data-barkui data-look="clean">${html(pin)}</div>`)
      const [ink, fill] = ['color', 'background-color'].map((prop) => look.value(doc.querySelector('[data-read]'), prop))
      expect(ink, html(pin)).toBeDefined()
      expect(fill, html(pin)).toBeDefined()
      expect(ink, html(pin)).not.toBe(fill)
    }
  })
  it('a segmented control, toolbar or trigger paints the same ground with the surface on it as round it', () => {
    const sheets = { folder: lookOf(), 'sheet by sheet': lookOf('sheet by sheet'), tools: cascade(spell(readSheet(pinStates(toolsFile('0.0.0-test', parts))))) }
    expect(SURFACES.length).toBeGreaterThan(0)
    for (const [name, look] of Object.entries(sheets)) for (const scheme of SCHEMES) for (const surface of SURFACES) {
      const on = `data-surface="${surface}"`
      const doc = page(`<div data-barkui data-look="clean" data-color-scheme="${scheme}">
        <div id="round" ${on}></div>
        <div data-slot="segmented-control" ${on}></div><div data-slot="toolbar" ${on}></div>
        <button data-slot="menu-trigger" ${on}>Menu</button><button data-slot="popover-trigger" ${on}>More</button>
      </div>`)
      const ground = look.colour(doc.getElementById('round'), 'background-color')
      expect(rgba(ground)[3], surface).toBe(1)
      for (const el of doc.querySelectorAll('[data-slot]')) {
        const at = `${name}, ${scheme}, ${surface}, ${el.dataset.slot}`
        expect(ground, at).toBe(look.colour(el, '--ui-background'))
        expect(look.colour(el, 'background-color'), at).toBe(ground)
      }
      for (const slot of ['menu-trigger', 'popover-trigger']) {
        const at = `${name}, ${scheme}, ${surface}, ${slot}`
        const [hover, press, open] = [PIN.hover, PIN.press, 'data-open'].map((pin) => {
          const body = `<button data-slot="${slot}" ${on} ${pin}>More</button>`
          const el = page(`<div data-barkui data-look="clean" data-color-scheme="${scheme}">${body}</div>`).querySelector('button')
          const fill = rgba(look.colour(el, 'background-color'))
          expect(fill[3], at).toBe(1)
          expect(ratio(fill, rgba(ground)), at).toBeGreaterThan(1.05)
          expect(ratio(rgba(look.colour(el, 'color')), fill), at).toBeGreaterThanOrEqual(4.5)
          return { fill, edge: look.colour(el, 'border-color') }
        })
        expect(press.fill, at).not.toEqual(hover.fill)
        for (const other of [hover, press]) expect(open.edge, at).not.toBe(other.edge)
        expect(ratio(rgba(open.edge), rgba(ground)), at).toBeGreaterThanOrEqual(3)
      }
    }
  })
  it('a choice or a group of tools with a surface of its own is painted in it, and its words can be read there', () => {
    const own = cascade(spell(readSheet(pinStates(toolsFile('0.0.0-test', parts)))))
    const word = '<button id="word" data-slot="segmented-control-item" data-unchecked>Web</button>'
    const tool = '<button id="word" data-slot="toggle">Bold</button>'
    let read = 0
    for (const surface of SURFACES) for (const scheme of SCHEMES) {
      const group = `<div data-slot="toolbar"><div id="on" data-slot="toolbar-group" data-surface="${surface}">${tool}</div></div>`
      const cases = [
        ['a choice that is the root', own, `<div id="on" data-barkui data-look="clean" data-surface="${surface}" data-color-scheme="${scheme}" data-slot="segmented-control">${word}</div>`, ''],
        ['a choice in a root', own, `<div data-barkui data-look="clean" data-color-scheme="${scheme}"><div id="on" data-surface="${surface}" data-slot="segmented-control">${word}</div></div>`, ''],
        ['a group in a root', own, `<div data-barkui data-look="clean" data-color-scheme="${scheme}">${group}</div>`, ''],
        ...Object.keys(SHAPES).map((shape) => [`a group, ${shape}`, lookOf(shape), group, `data-look="clean" data-color-scheme="${scheme}"`]),
      ]
      for (const [name, look, body, html] of cases) {
        const doc = page(body, html)
        const [el, words] = ['on', 'word'].map((id) => doc.getElementById(id))
        const at = `${name}, ${surface}, ${scheme}`
        const ground = look.colour(el, 'background-color')
        expect(ground, at).toBe(look.colour(el, '--ui-background'))
        expect(ratio(rgba(look.colour(words, 'color')), rgba(ground)), at).toBeGreaterThanOrEqual(4.5)
        read++
      }
    }
    expect(read).toBe(SURFACES.length * SCHEMES.length * 5)
  })
  it('names no side by left or right, so it turns with the text', () => {
    expect(base.slice(base.indexOf('/* The clean look')).replace(/\/\*[^]*?\*\//g, '')).not.toMatch(/\b(left|right)\b/)
  })
})

describe('the page in both looks', () => {
  it('is one markup: the attribute on <html> and the title are all that differs', () => {
    const [clean, retro] = ['clean', 'retro'].map(renderLookPage)
    expect(clean).not.toBe(retro)
    expect(clean.replace('<html lang="en" data-look="clean">', '<html lang="en" data-look="retro">').replace('<title>BarkUI, clean', '<title>BarkUI, retro')).toBe(retro)
  })
  it('holds each of the six parts, with a choice made, an error, something off and something read-only', () => {
    const doc = parser.parseFromString(renderLookPage('clean'), 'text/html')
    for (const name of LOOKED) expect(doc.querySelectorAll(parts.find((p) => p.name === name).json.element).length, name).toBeGreaterThan(0)
    for (const s of ['[data-slot="segmented-control-item"][data-checked]', '[data-slot="toggle"][data-pressed]', '[data-slot="input"][data-invalid]', '[data-slot="input"][data-readonly]', '[data-slot="input"][data-disabled]', '[data-slot="menu-item"][data-disabled]']) expect(doc.querySelector(s), s).not.toBeNull()
  })
  it('nests each look in the other, three deep', () => {
    const doc = parser.parseFromString(renderLookPage('nested'), 'text/html')
    const chain = (el) => { const out = []; for (let n = el; n; n = n.parentElement) if (n.dataset.piece) out.unshift(n.dataset.look); return out.join(' > ') }
    expect([...doc.querySelectorAll('[data-piece]')].map(chain)).toEqual(['clean', 'clean > retro', 'clean > retro > clean', 'retro', 'retro > clean', 'retro > clean > retro'])
  })
})
