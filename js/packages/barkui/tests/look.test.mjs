// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// The two looks, data-look="clean" and data-look="retro" (css/base.css, last two blocks). Four halves of one promise:
//   nothing    with no attribute not one rule of either reaches any part, on any screen
//   nested     clean in retro and retro in clean, at any depth: each piece is what it is alone, value for value
//   contrast   words at 4.5:1; a field's line, the frame round a choice and the focus ring at 3:1, worked out from the
//              values on every ground they stand on, and red when one of those values is made weaker
//   states     hover, pressed, chosen, focus, off, open and error, a finger, less motion and forced colours
// The look is computed, not drawn (dist-cascade.mjs), from the folder and from the sheets one by one, since apps load
// both. What it looks like is for the pictures (build/look-shots.mjs). The clean look comes first; the retro look has a
// part of its own at the end, and what is said of both, nothing and nested, is said once.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { beforeEach, describe as group, expect, it as test, vi } from 'vitest'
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

beforeEach(() => expect.hasAssertions())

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
      if (d.prop === 'background' && splitTop(d.value, ',').length === 1) {
        const background = ['position', 'size', 'repeat', 'origin'].map((name) => ({ ...d, prop: `background-${name}`, value: 'initial' }))
        return [d, { ...d, prop: 'background-color' }, { ...d, prop: 'background-image', value: 'none' }, ...background]
      }
      // Horizontal, left to right. Keep all four edges, including a later reset of just one.
      const sides = ['block-start', 'inline-end', 'block-end', 'inline-start']
      const spread = (value) => {
        const [a, b = a, c = a, e = b] = splitTop(value, ' ')
        return [a, b, c, e]
      }
      if (/^padding(-block)?$/.test(d.prop)) {
        const [start, second, bottom] = spread(d.value)
        return [d, { ...d, prop: 'padding-block-start', value: start }, { ...d, prop: 'padding-block-end', value: d.prop === 'padding' ? bottom : second }]
      }
      if (/^padding-(top|bottom)$/.test(d.prop)) return [d, { ...d, prop: d.prop === 'padding-top' ? 'padding-block-start' : 'padding-block-end' }]
      const physical = { top: 'block-start', bottom: 'block-end', left: 'inline-start', right: 'inline-end' }
      const prop = d.prop.replace(/^border-(top|bottom|left|right)\b/, (_, side) => 'border-' + physical[side])
      const border = /^border(?:-(block|inline)(?:-(start|end))?)?(?:-(width|style|color))?$/.exec(prop)
      if (border || d.prop === 'outline') {
        const [, axis, end, key] = border ?? []
        const [width, style = 'none', color = 'currentColor'] = splitTop(d.value, ' ')
        const values = key ? [[key, d.value]] : Object.entries({ width, style, color })
        const out = [d]
        for (const [part, value] of values) {
          if (!axis && !key) out.push({ ...d, prop: `${d.prop}-${part}`, value })
          if (!border) continue
          const names = !axis ? sides : end ? [`${axis}-${end}`] : [`${axis}-start`, `${axis}-end`]
          const all = key ? spread(value) : names.map(() => value)
          names.forEach((side, i) => out.push({ ...d, prop: `border-${side}-${part}`, value: all[i] }))
        }
        return out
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
  it('without a look the popover cross stays 12px from the top and the end of the title', () => {
    for (const shape of Object.keys(SHAPES)) {
      const el = page('<button data-slot="popover-close" data-popover-corner></button>').querySelector('button')
      const read = (prop) => lookOf(shape).value(el, prop)
      expect(['inset-block-start', 'inset-inline-end'].map((p) => px(read(p))), shape).toEqual([12, 12])
      expect(['top', 'right'].map(read), shape).toEqual([undefined, undefined])
    }
  })
  // Every element of every part against every rule of the looks is slow work on a busy machine, so each screen is a test
  // of its own.
  for (const screen of Object.keys(SCREENS))
    it(`not one rule of either look reaches any part, on ${screen}`, () => {
      let read = 0
      const reached = []
      const { rules, look } = own(screen)
      expect(rules.length, screen).toBeGreaterThan(60)
      for (const part of parts) for (const html of ['', 'data-profile="quiet"', 'data-corner="smooth" data-skin="ember"', 'data-surface="inverse"']) {
        const doc = page(part.example, html)
        for (const el of [doc.documentElement, doc.body, ...doc.body.querySelectorAll('*')]) {
          read++
          for (const { rule } of look.matching(el)) reached.push(`${screen}, ${html || 'no attribute'}, ${part.name}: ${rule.selector}`)
        }
      }
      expect(read, screen).toBeGreaterThan(4000)
      expect(reached).toEqual([])
    })
  it('and with either every one of the six parts is reached, so the test above is not looking at nothing', () => {
    const { look } = own('a mouse')
    for (const which of ['clean', 'retro']) for (const name of LOOKED) {
      const doc = page(parts.find((p) => p.name === name).example, `data-look="${which}"`)
      const hit = [...doc.body.querySelectorAll('[data-slot]')].filter((el) => look.matching(el).length)
      expect(hit.length, `${which}, ${name}`).toBeGreaterThan(3)
    }
  })
  it('the rest of the sheet does not know of them: only the last two blocks name them', () => {
    const at = base.indexOf('/* The clean look, data-look="clean"')
    expect(at).toBeGreaterThan(base.indexOf('@keyframes bark-spin'))
    expect(base.slice(0, at)).not.toMatch(/data-look|--bark-(clean|retro)-/)
    // Neither reads the other's names.
    const then = base.indexOf('/* The retro look, data-look="retro"')
    expect(then).toBeGreaterThan(at)
    expect(base.slice(at, then)).not.toMatch(/--bark-retro-/)
    expect(base.slice(then)).not.toMatch(/--bark-clean-/)
  })
})

/** Every value the sheets set on every element of `root`, but the looks' own names. */
const valuesIn = (look, root) => [...root.querySelectorAll('*')].map((el) => Object.fromEntries(look.properties(el).filter((p) => !/^--bark-(clean|retro)-/.test(p)).sort().map((p) => [p, look.colour(el, p)])))
const box = (looksIn, inner) => looksIn.reduceRight((html, name, i) => `<div data-look="${name}"${i === looksIn.length - 1 ? ' id="in"' : ''}>${html}</div>`, inner)

/** What a part is alone, in no look or in one root of either look: read once, and held against every nest. */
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
  // Alone, a piece stands in one root of its own look.
  const CASES = [
    [['clean', 'retro'], ['retro']],
    [['retro', 'clean'], ['clean']],
    [['clean', 'retro', 'clean'], ['clean']],
    [['retro', 'clean', 'retro'], ['retro']],
    [['clean', 'clean'], ['clean']],
    [['retro', 'retro'], ['retro']],
    [['clean', 'retro', 'clean', 'retro'], ['retro']],
  ]
  it('has nests to compare', () => expect(CASES.length).toBeGreaterThan(0))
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
  it('the two looks are two, and neither is the page with none: no part of the six has the same values in any pair', () => {
    for (const name of LOOKED) {
      const { example } = parts.find((p) => p.name === name)
      const all = [['clean'], ['retro'], []].map((alone) => JSON.stringify(aloneIn(alone, 'folder', 'light', name, example)))
      expect(new Set(all).size, name).toBe(3)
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
    const named = sheet.rules.filter((r) => r.decls.some((d) => /^--(ui-|bark-(?!clean-|retro-))/.test(d.prop)))
    expect(named.length).toBeGreaterThan(5)
    // What may set such a name: the box itself, never a root or a box of parts.
    for (const r of named) expect(r.selector).not.toMatch(/data-slot="(menu-content|popover-content|toolbar|segmented-control|field)"\]$/)
    const doc = page('<div id="r" data-look="clean"><div id="p" data-slot="popover-content"></div></div>', '')
    for (const id of ['r', 'p']) expect(sheet.look.properties(doc.getElementById(id)).filter((p) => /^--(ui-|bark-(?!clean-|retro-))/.test(p)), id).toEqual([])
  })
  it('a lone part may carry the attribute, and paints no ground round itself', () => {
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      const doc = page('<button id="it" data-slot="button" data-look="clean">Save</button><div data-look="clean"><button id="in" data-slot="button">Save</button></div><div data-look="clean"><button id="re" data-slot="button" data-look="retro">Save</button></div><button id="no" data-slot="button">Save</button><div data-look="retro"><button id="alone" data-slot="button">Save</button></div><button id="one" data-slot="button" data-look="retro">Save</button>', `data-color-scheme="${scheme}"`)
      const read = (id) => ['background-color', 'border-color', 'color', 'height', 'clip-path', 'border-radius', 'font-size', 'padding-inline'].map((p) => look.colour(doc.getElementById(id), p))
      expect(read('it'), at).toEqual(read('in'))
      for (const id of ['re', 'one']) expect(read(id), `${at}, ${id}`).toEqual(read('alone'))
      expect(read('it'), at).not.toEqual(read('no'))
      expect(read('re'), at).not.toEqual(read('no'))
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
    // The cascade above reads no ::placeholder, so what each look's field reads there is asked of the sheet.
    const { rules } = own('a mouse')
    for (const [end, prop, names] of [['::placeholder', 'color', ['--bark-clean-faint', '--bark-retro-soft']], ['::selection', 'background-color', ['--bark-clean-sel']]]) {
      const said = rules.filter((r) => r.selector.endsWith(`[data-slot="input"])${end}`)).flatMap((r) => r.decls.filter((d) => d.prop === prop).map((d) => d.value))
      expect(said, end).toEqual(names.map((name) => `var(${name})`))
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
  ['placeholder', field(), ['rest', 'hover'], 'words', 'placeholder'],
  ['field', field(), ['rest', 'hover'], 'edge'],
  ['field, read-only', field('data-readonly'), ['rest', 'hover'], 'edge'],
  ['field, wrong', field('data-invalid'), ALL, 'edge'],
  ['choice, chosen', choice('data-checked'), ALL, 'frame'],
  ['format, on', bar('toggle', 'data-pressed'), ALL, 'frame'],
  ['button', button(), ['focus'], 'ring'],
  ['button, main', button('data-variant="solid"'), ['focus'], 'ring'],
  ['menu trigger', (s) => `<button data-read data-slot="menu-trigger" ${s}>More</button>`, ['focus'], 'ring'],
  ['popover close', (s) => `<button data-read data-slot="popover-close" aria-label="Close" ${s}><svg></svg></button>`, ['focus'], 'ring'],
  ['choice, chosen', choice('data-checked'), ['focus'], 'ring'],
  ['format, on', bar('toggle', 'data-pressed'), ['focus'], 'ring'],
  ['field', field(), ['focus'], 'ring'],
  ['menu row, under the hand', row('data-highlighted'), ['focus'], 'ring'],
]
const FLOOR = { words: 4.5, edge: 3, frame: 3, ring: 3 }
/** What a look says of itself: its grounds, what its choices lie on, its placeholder's ink, how its focus ring is drawn and
    what else of it is read. */
const CLEAN = {
  grounds: ['--bark-clean-desk', '--bark-clean-window', '--bark-clean-pane', '--bark-clean-menu'],
  track: '[data-slot="segmented-control"], [data-slot="toolbar-group"]',
  placeholder: '--bark-clean-faint',
  // Outside the box the ring lies on the ground, with the ground between; inside a row it lies on the row's fill.
  ring: (read, name, ground, fill) => {
    const ring = /^2px solid (.+)$/.exec(read('outline') ?? '')
    if (!ring) throw new Error(`${name}: no ring, ${read('outline')}`)
    return ratio(rgba(ring[1]), px(read('outline-offset')) < 0 ? fill : ground)
  },
  more: [],
}
const casesOf = (read) => read.flatMap(([name, html, states, kind, ink]) => states.map((state) => ({ name: `${name}, ${state}`, html: html(PIN[state]), kind, ink })))
const CASES = casesOf(READ)

/** A retro box has no border to be seen and no plain fill: three rectangles are painted in the line's colour and three in the
    fill's (css/base.css, the last block). Asked for either colour, this answers with what is painted; a box that is drawn in
    any other way answers for itself. At rest the line is the fourth layer, under the keys, where there are 15, the last. */
const painted = (look) => ({
  ...look,
  colour(el, prop) {
    const own = look.colour(el, prop)
    if ((prop !== 'border-color' && prop !== 'background-color') || look.colour(el, 'border-color') !== 'transparent') return own
    const images = splitTop(look.colour(el, 'background-image') ?? 'none')
    if (images.length !== 9 && images.length !== 15) return own
    return inkOf(images[prop === 'background-color' ? 0 : images.length === 9 ? 3 : 14])
  },
})
const inkOf = (image) => {
  const [, ink] = /^linear-gradient\((.+) 0 0\)$/.exec(image) ?? []
  if (!ink) throw new Error(`a layer the test cannot read: ${image}`)
  return ink
}
/** Every case under one root, as { name, kind, ground, got }. A row, and all else on a menu, stands on the menu alone. */
function measure(sheets, html, of = CLEAN) {
  const look = painted(sheets)
  const cases = [...CASES, ...casesOf(of.more)]
  const doc = page(`<main id="root">${cases.map((c, i) => `<div data-case="${i}">${c.html}</div>`).join('')}</main>`, html)
  const found = []
  for (const [i, c] of cases.entries()) {
    const el = doc.querySelector(`[data-case="${i}"] [data-read]`)
    const get = (prop) => look.colour(el, prop)
    const layer = el.parentElement.closest('[data-slot="menu-content"], [data-slot="popover-content"]')
    const grounds = layer ? [look.colour(layer, 'background-color')] : [...new Set(of.grounds.map(get))]
    const track = el.closest(of.track)
    for (const text of grounds) {
      const behind = rgba(text)
      if (behind[3] !== 1) throw new Error(`${c.name}: a ground that is seen through, ${text}`)
      // A choice and a tool that stays on lie on their group's track, and that on the ground.
      const ground = track ? on(rgba(look.colour(track, 'background-color') ?? 'transparent'), behind) : behind
      const fill = on(rgba(get('background-color') ?? 'transparent'), ground)
      const line = () => rgba(of.line ? of.line(get) : get('border-color'))
      const got = {
        words: () => ratio(rgba(get(c.ink ? of[c.ink] : 'color')), fill),
        edge: () => ratio(on(line(), fill), ground),
        frame: () => Math.min(ratio(on(line(), fill), ground), ratio(on(line(), fill), fill)),
        ring: () => of.ring(get, c.name, ground, fill),
      }[c.kind]()
      found.push({ name: c.name, kind: c.kind, ground: text, got })
    }
  }
  return found
}
const under = (found) => found.filter((f) => !(f.got >= FLOOR[f.kind])).map((f) => `${f.kind}: ${f.name} on ${f.ground}: ${f.got.toFixed(2)}:1, under ${FLOOR[f.kind]}`)

describe('contrast', () => {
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
    expect(read).toBeGreaterThan(0)
    expect(read).toBe(skins.length * SURFACES.length * 2 * CASES.length)
  }, 60_000)
  // Each of the values a reading rests on, made a little weaker in both schemes: the reading of that kind must fall.
  const WEAKER = {
    '--bark-clean-ink': ['light-dark(#0a0a0a, #ededef)', 'light-dark(#808080, #7c7c7e)', 'words'],
    '--bark-clean-soft': ['light-dark(#606060, #a8a8aa)', 'light-dark(#747474, #868688)', 'words'],
    '--bark-clean-faint': ['light-dark(#6b6b6b, #949496)', 'light-dark(#7c7c7c, #7e7e80)', 'words'],
    '--bark-clean-danger': ['light-dark(#b42222, #ff9a9a)', 'light-dark(#cc3a3a, #d06a6a)', 'words'],
    '--bark-clean-solid-ink': ['light-dark(#ffffff, #0a0a0a)', 'light-dark(#8a8a8a, #6a6a6a)', 'words'],
    '--bark-clean-line': ['light-dark(#858585, #7c7c7e)', 'light-dark(#929292, #6c6c6e)', 'edge'],
    '--bark-clean-mark': ['light-dark(#666666, #b0b0b2)', 'light-dark(#828282, #868688)', 'frame'],
    '--bark-clean-lit': ['light-dark(#ad5d00, #ffdca8)', 'light-dark(#d88a30, #6a5a40)', 'ring'],
  }
  it('has colours to weaken', () => expect(Object.keys(WEAKER).length).toBeGreaterThan(0))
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
  it('a text field keeps its desktop size and reaches 16px on narrow screens or with a coarse pointer', () => {
    let read = 0
    for (const css of [SHAPES.folder(base), SHAPES['sheet by sheet'](base), toolsFile('test', parts)]) {
      for (const width of [390, 600, 601, 1280]) for (const pointer of ['fine', 'coarse']) {
        const look = cascade(readSheet(css, { width, pointer }))
        for (const where of ['', 'data-look="clean"', 'data-look="retro"', 'data-profile="quiet"']) {
          const el = page(`<div data-barkui ${where}>${field()('')}</div>`).querySelector('input')
          const desktop = where === 'data-look="clean"' ? 13 : 14
          expect(px(look.value(el, 'font-size')), `${where} ${width} ${pointer}`).toBe(width <= 600 || pointer === 'coarse' ? 16 : desktop)
          read++
        }
      }
    }
    expect(read).toBe(96)
  })
  it('keeps the wide mouse size when the page makes inputs inherit a 16px font', () => {
    // Spell out the size in the font shorthand. An unlayered reset beats even the parts layer in the folder.
    const reset = 'section { font-size: 1rem } input, textarea { font: inherit; font-size: inherit }'
    const sheets = { folder: SHAPES.folder(base), loose: SHAPES['sheet by sheet'](base), tools: toolsFile('test', parts) }
    expect.assertions(12)
    for (const [name, css] of Object.entries(sheets)) {
      const look = cascade(readSheet(css + reset))
      for (const where of ['', 'data-look="clean"', 'data-look="retro"', 'data-profile="quiet"']) {
        const el = page('<div data-barkui ' + where + '><section>' + field()('') + '</section></div>').querySelector('input')
        const size = look.value(el, 'font-size')
        const desktop = where === 'data-look="clean"' ? 13 : 14
        expect(px(size === 'inherit' ? look.value(el.parentElement, 'font-size') : size), name + ' ' + where).toBe(name === 'folder' ? 16 : desktop)
      }
    }
  })
  it('a control is 28px for a pointer, and 44 for a finger; only the kind of pointer decides', () => {
    expect(HIGH.length).toBeGreaterThan(0)
    for (const shape of Object.keys(SHAPES)) for (const [name, html, prop, high] of HIGH) {
      expect(px(get(html(''), { shape })(prop)), `${shape}, ${name}`).toBe(high)
      expect(px(get(html(''), { shape, screen: 'a finger' })(prop)), `${shape}, ${name}, a finger`).toBe(44)
    }
    expect(px(get(field()(''), { screen: 'a finger' })('font-size'))).toBe(16)
    expect(px(get(button('')(''))('font-size'))).toBe(13)
    expect(base.slice(base.indexOf('/* The clean look'))).not.toMatch(/\((min|max)-width/)
  })
  it('a clean button keeps the outside ring and the same amber on solid', () => {
    each((shape, scheme, where) => {
      for (const variant of ['', 'solid', 'ghost', 'destructive']) for (const size of ['', 'sm', 'lg']) for (const off of ['', 'data-disabled']) {
        const attrs = [variant && `data-variant="${variant}"`, size && `data-size="${size}"`, off].join(' ')
        const doc = page(button(attrs)(PIN.focus), `data-look="clean" data-color-scheme="${scheme}"`)
        const at = `${where}, ${attrs}`
        for (const screen of ['a mouse', 'forced colours']) {
          const read = (prop) => lookOf(shape, screen).colour(doc.querySelector('button'), prop)
          expect([read('outline-width'), read('outline-style')], at).toEqual(['2px', 'solid'])
          expect(read('outline-offset'), at).toBe('2px')
          const amber = scheme === 'light' ? '#ad5d00' : '#ffdca8'
          expect(read('--bark-clean-lit'), at).toBe(amber)
          expect(read('outline-color'), at).toBe(screen === 'forced colours' ? 'Highlight' : amber)
        }
      }
    })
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
  it('Share has the same shape, motion and focus in File as in a menu on its own', () => {
    const states = [...Object.values(PIN), 'data-open', 'data-highlighted', 'data-disabled', 'data-open data-highlighted',
      'data-disabled data-highlighted', 'data-disabled data-open', ...[PIN.hover, PIN.press, PIN.focus].map((pin) => `data-highlighted ${pin}`)]
    const corners = [['', ''], ['data-corner="square"', ''], ['', 'data-corner="square"']]
    const modes = [...Object.keys(SHAPES), 'tools']
    const toolsCss = pinStates(toolsFile('0.0.0-test', parts))
    const rows = states.map((s) => `<ui-menu-sub><ui-menu-sub-trigger data-slot="menu-trigger" ${s}>Share</ui-menu-sub-trigger></ui-menu-sub>`).join('')
    const menu = (state) => `<ui-menu role="none">
      <ui-menu-trigger role="none"><button data-slot="menu-trigger" data-${state}>File</button></ui-menu-trigger>
      <ui-menu-content data-slot="menu-content" data-${state}>${state === 'open' ? rows : ''}</ui-menu-content></ui-menu>`
    const bar = `<ui-menubar data-slot="menubar">${menu('open')}${menu('closed')}</ui-menubar>`
    expect(modes.length).toBe(3)
    for (const list of [Object.values(PIN), states, corners, SCHEMES, Object.keys(SCREENS)]) expect(list.length).toBeGreaterThan(0)
    for (const mode of modes) for (const [screen, media] of Object.entries(SCREENS)) {
      const look = mode === 'tools' ? cascade(spell(readSheet(toolsCss, media))) : lookOf(mode, screen)
      for (const scheme of SCHEMES) for (const [outer, inner] of corners) {
        const doc = page(`<div data-look="clean" ${inner}>${bar}${menu('open')}</div><div ${inner}>${bar}</div>`, `data-barkui ${outer} data-color-scheme="${scheme}"`)
        const [clean, plain] = doc.body.children
        const same = (a, b, state) => {
          const at = `${mode}, ${screen}, ${scheme}, ${outer} / ${inner}, ${state}`
          const props = [...new Set([...look.properties(a), ...look.properties(b)])]
          expect(props.length, at).toBeGreaterThan(10)
          const read = (el) => Object.fromEntries(props.map((p) => [p, look.colour(el, p)?.replace(/\s+/g, ' ') ?? (p === 'clip-path' ? 'none' : undefined)]))
          expect(read(a), at).toEqual(read(b))
        }
        const share = clean.querySelectorAll('ui-menu-sub-trigger')
        expect(share.length).toBe(2 * states.length)
        for (const [i, state] of states.entries()) same(share[i], share[states.length + i], state || 'rest')
        const file = (root, state) => root.querySelector(`ui-menubar button[data-${state}]`)
        same(file(clean, 'open'), file(plain, 'open'), 'File open')
        same(file(clean, 'closed'), file(plain, 'closed'), 'File closed')
      }
    }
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
  it('off is paler words, never a grey block; open stays lit; an error is in the words, the line and the caret', () => {
    for (const shape of Object.keys(SHAPES)) {
      for (const [name, html] of HIGH) {
        const off = get(html(`data-disabled ${PIN.hover}`), { shape })
        // A field's words and the chosen answer can still be read.
        expect(off('color') ?? off('--bark-input-fg'), name).toBe(off(/^(field|choice)$/.test(name) ? '--bark-clean-faint' : '--bark-clean-off'))
        expect(off('opacity') ?? '1', name).toBe('1')
        if (name !== 'choice') expect(off('background-color') ?? 'transparent', name).toBe('transparent')
      }
      const open = get('<button data-read data-slot="menu-trigger" data-open>More</button>', { shape })
      expect(open('background-color')).toBe(open('--bark-clean-on'))
      const wrong = get(field('data-invalid')(PIN.focus), { shape })
      for (const prop of ['border-color', 'caret-color']) expect(wrong(prop), prop).toBe(wrong('--bark-clean-danger'))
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
        expect(ratio(rgba(it('border-color')), rgba(it('--bark-clean-window'))), `${shape}, ${scheme}, ${html('')}`).toBeGreaterThan(1.8)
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
  it('clean keeps the original surface fills in each loading mode', () => {
    const lifted = cascade(spell(readSheet(pinStates(toolsFile('0.0.0-test', parts)))))
    expect(SURFACES.length).toBeGreaterThan(0)
    for (const look of [lookOf(), lookOf('sheet by sheet'), lifted]) for (const scheme of SCHEMES) for (const surface of SURFACES) {
      const on = `data-surface="${surface}"`
      const doc = page(`<div data-barkui data-look="clean" data-color-scheme="${scheme}">
        <div id="round" ${on}></div><div data-slot="segmented-control" ${on}></div><div data-slot="toolbar" ${on}></div>
        <button data-slot="menu-trigger" ${on}>Menu</button><button data-slot="popover-trigger" ${on}>More</button>
        ${button(on)('')}${button(on)('data-variant="solid" data-disabled')}${close(on)}</div>`)
      const ground = look.colour(doc.getElementById('round'), 'background-color')
      const boxes = doc.querySelectorAll('[data-slot]')
      expect(rgba(ground)[3], surface).toBe(1)
      expect(boxes.length).toBe(7)
      for (const el of boxes) {
        const ordinary = el.dataset.slot === 'button' && !el.hasAttribute('data-disabled')
        const painted = look === lifted || (ordinary && look === lookOf())
        expect(look.colour(el, 'background-color'), el.dataset.slot).toBe(painted ? ground : 'transparent')
        if (ordinary && look !== lifted) expect(look.colour(el, '--bark-button-bg')).toBe('transparent')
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

describe('the dialog and the page behind it', () => {
  const sheets = { ...Object.fromEntries(Object.entries(SHAPES).map(([name, build]) => [name, build(base)])), tools: toolsFile('0.0.0-test', parts) }
  const example = (name) => parts.find((part) => part.name === name).example
  const length = (value, height) => px(value.replace(/(\d*\.?\d+)dvh/g, (_, n) => `${n * height / 100}px`))
  function* views(width) {
    for (const [name, css] of Object.entries(sheets)) {
      const look = cascade(readSheet(css, { width }))
      for (const profile of ['', 'data-look="clean"', 'data-look="retro"', 'data-profile="quiet"']) {
        const render = (part) => page(`<div data-barkui ${profile}>${example(part)}</div>`)
        yield { name, look, render, at: `${name} ${profile} at ${width}px` }
      }
    }
  }

  it('gives back the two gaps below 288px and keeps the scroll limit above it', () => {
    for (const width of [320, 1280]) for (const { look, render, at } of views(width)) {
      const box = render('dialog').getElementById('dialog-rename-content')
      box.setAttribute('popover', 'manual')
      box.setAttribute('data-open', '')
      expect(box.matches('[popover][data-open]') && box.textContent.includes('Rename page')).toBe(true)
      const [start, end] = splitTop(look.value(box, 'inset-block'), ' ')
      for (const [height, top, cap] of [[180, 10, 160], [140, 0, 140], [287, 63.5, 160], [288, 64, 160], [900, 64, 772]]) {
        expect([length(start, height), length(look.value(box, 'max-height'), height)], `${at} by ${height}`).toEqual([top, cap])
      }
      expect([end, look.value(box, 'margin-block')], at).toEqual(['auto', '0'])
    }
  })

  it('puts the cross in the space reserved at the inline end of the title', () => {
    for (const { look, render, at } of views(1280)) for (const dir of ['rtl', 'ltr']) {
      const doc = render('dialog')
      const box = doc.getElementById('dialog-rename-content')
      box.dir = dir
      const cross = box.querySelector('[data-dialog-corner]')
      const title = box.querySelector('[data-slot="dialog-title"]')
      expect(cross.closest('[dir]').dir).toBe(dir)
      expect(look.value(cross, 'position')).toBe('absolute')
      expect(look.value(cross, 'right'), at).toBeUndefined()
      expect(px(look.value(cross, 'inset-inline-end')), at).toBe(16)
      expect(px(look.value(title, 'padding-inline-end'))).toBeGreaterThanOrEqual(px(look.value(cross, 'width')))
    }
  })

  it('holds the open position after data-open goes and preserves the unscripted page', () => {
    for (const { name, look, render, at } of views(320)) {
      // The cascade caches each element. Give each step its own copy of the actual example.
      const panel = () => render('dialog').getElementById('dialog-rename-content')
      const printed = panel()
      expect(printed.matches('[popover], [data-open]')).toBe(false)
      const open = panel()
      const closing = panel()
      for (const box of [open, closing]) {
        box.setAttribute('popover', 'manual')
        box.setAttribute('data-open', '')
      }
      closing.removeAttribute('data-open')
      expect(closing.matches('[popover]:not([data-open])')).toBe(true)
      const placement = (el) => ['position', 'inset', 'inset-block', 'margin', 'margin-block', 'z-index', 'max-height'].map((p) => look.value(el, p))
      expect(look.value(open, 'position'), at).toBe('fixed')
      expect(placement(closing), at).toEqual(placement(open))
      expect(look.value(printed, 'position'), at).toBe(name === 'tools' ? 'fixed' : 'relative')
      if (name !== 'tools') {
        expect(['inset', 'margin', 'z-index'].map((p) => look.value(printed, p))).toEqual(['auto', '0', 'auto'])
        expect(length(look.value(printed, 'max-height'), 180)).toBe(52)
      }
    }
  })

  it('halves only the sample inputs when a dialog makes the page inert at phone width', () => {
    for (const width of [390, 600, 601]) for (const { look, render, at } of views(width)) for (const inert of [false, true]) {
      const doc = render('autocomplete')
      const live = doc.getElementById('autocomplete-link-input')
      const samples = doc.querySelectorAll('[data-demo-row][inert] > input')
      expect(samples.length).toBe(6)
      if (inert) doc.getElementById('autocomplete-link-field').setAttribute('inert', '')
      expect(Boolean(live.closest('[inert]'))).toBe(inert)
      const full = look.value(live, '--bark-autocomplete-width')
      expect(px(full)).toBe(256)
      for (const sample of samples) expect(look.value(sample, 'width'), at).toBe(width <= 600 ? 'calc(50% - 5px)' : full)
      expect(look.value(live, 'width'), `${at}, inert=${inert}`).toBe(full)
    }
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
  it('has one choice of uneven words, so a box that cuts its longest is seen', () => {
    const doc = parser.parseFromString(renderLookPage('nested'), 'text/html')
    const lengths = [...doc.querySelectorAll('[data-look="retro"] > .lp-actions > [data-slot="segmented-control"]')].map((el) => [...el.querySelectorAll('[data-slot="segmented-control-item"]')].map((i) => i.textContent.length))
    expect(lengths.length).toBeGreaterThan(1)
    for (const each of lengths) expect(Math.max(...each) / Math.min(...each)).toBeGreaterThan(4)
  })
  it('nests each look in the other, three deep', () => {
    const doc = parser.parseFromString(renderLookPage('nested'), 'text/html')
    const chain = (el) => { const out = []; for (let n = el; n; n = n.parentElement) if (n.dataset.piece) out.unshift(n.dataset.look); return out.join(' > ') }
    expect([...doc.querySelectorAll('[data-piece]')].map(chain)).toEqual(['clean', 'clean > retro', 'clean > retro > clean', 'retro', 'retro > clean', 'retro > clean > retro'])
  })
})

// ---------- the retro look ----------
const RETRO_SLOTS = ['button', 'segmented-control', 'segmented-control-item', 'segmented-control-indicator', 'field-label', 'field-description', 'field-error', 'input', 'menu-trigger', 'popover-trigger', 'popover-close', 'popover-content', 'popover-title', 'popover-description', 'menu-content', 'menu-item', 'menu-checkbox-item', 'menu-radio-item', 'menu-item-indicator', 'menu-group-label', 'menu-shortcut', 'menu-separator', 'toolbar', 'toolbar-group', 'toolbar-separator', 'toolbar-button', 'toolbar-link', 'toggle']
const opener = (slot, more = '') => (s) => `<button data-read data-slot="${slot}" ${more} ${s}>More</button>`
const close = (s) => `<button data-read data-slot="popover-close" data-popover-corner aria-label="Close" ${s}><svg></svg></button>`
/** Each control, the measure that says how high it is, what that is for a pointer, and for a finger where it is not 44. */
const EVERY = [
  ['button', button(), 'height', 36], ['small button', button('data-size="sm"'), 'height', 28], ['main action', button('data-variant="solid" data-size="lg"'), 'height', 44],
  ['menu trigger', opener('menu-trigger'), 'height', 36], ['quiet menu trigger', opener('menu-trigger', 'data-variant="ghost"'), 'height', 36], ['popover trigger', opener('popover-trigger'), 'height', 36],
  ['popover close', close, 'height', 36], ['popover close, across', close, 'width', 36],
  ['choice', choice('data-unchecked'), 'height', 30, 38], ['choice, chosen', choice('data-checked'), 'height', 30, 38], ['format toggle', bar('toggle'), 'height', 30, 38], ['format, on', bar('toggle', 'data-pressed'), 'height', 30, 38],
  ['format button', bar('toolbar-button'), 'height', 30, 38], ['format link', bar('toolbar-link'), 'height', 30, 38], ['field', field(), 'height', 36], ['menu row', row(), 'min-height', 32],
]
const blank = (slot) => [slot, (s) => `<div data-read data-slot="${slot}" ${s}></div>`]
/** Every box, and the two that lie on the page's own words. All show the page in their corners. */
const CUT = [...EVERY.map(([name, html]) => [name, html]), ...['segmented-control', 'toolbar'].map(blank)]
const PANELS = ['menu-content', 'popover-content'].map(blank)
/** The boxes with a line of 1px of their own, which the keys double, and the rows of a menu: no line at rest, one of 2px then. */
const LINED = [...CUT.filter(([name]) => name !== 'menu row'), ...PANELS]
const ROWS = [
  ...['menu-item', 'menu-checkbox-item', 'menu-radio-item'].map((slot) => [slot, (s) => `<div data-slot="menu-content"><span data-read data-slot="${slot}" ${s}>Rename</span></div>`]),
  ['a row that opens a menu', (s) => `<div data-slot="menu-content">${opener('menu-trigger')(s)}</div>`],
]
const CORNERS = [['', 4], ['data-corner="soft"', 4], ['data-corner="stitch"', 2], ['data-corner="round"', 6], ['data-corner="square"', 0]]

/** Everything that draws the box and its line. */
const DRAWN = ['image', 'position', 'size', 'repeat', 'origin', 'clip'].map((p) => `background-${p}`)
const ofRetro = (rule) => Boolean(rule.scope?.from.some((s) => s.includes('data-look="retro"')))

describe('the retro look', () => {
  it('the lists of shapes, corners, boxes and rows all have something to check', () => {
    const lists = {
      SHAPES, SCREENS, SCHEMES, SURFACES, LOOKED, parts, skins: skinNames(tokens), PIN, ALL, READ, CASES, FLOOR,
      clean: CLEAN.grounds, retro: RETRO.grounds, more: RETRO.more, RETRO_SLOTS, EVERY, CUT, PANELS, LINED, ROWS,
      CORNERS, DRAWN, HOSTS, SIZES, FILLS,
    }
    for (const [name, list] of Object.entries(lists)) expect(Object.keys(list).length, name).toBeGreaterThan(0)
    for (const [name, , states] of [...READ, ...RETRO.more]) expect(states.length, name).toBeGreaterThan(0)
  })
  const at = (look, body, html = 'data-look="retro" data-color-scheme="light"') => {
    const doc = page(body, html)
    return (prop, el = doc.querySelector('[data-read]')) => painted(look).colour(el, prop)
  }
  /** What the sheet says of the box itself, painted or not. */
  const bare = (look, body, html) => { const el = page(body, html).querySelector('[data-read]'); return (prop) => look.colour(el, prop) }
  const get = (body, { shape = 'folder', screen, scheme = 'light', html = '' } = {}) => at(lookOf(shape, screen), body, `data-look="retro" data-color-scheme="${scheme}" ${html}`)
  const RETRO = {
    grounds: ['--bark-retro-desk', '--bark-retro-window', '--bark-retro-menu'],
    track: '[data-slot="segmented-control"], [data-slot="toolbar"]',
    placeholder: '--bark-retro-soft',
    // The outer line is the box's own edge and is read against the ground outside; both are read against the gap between. A
    // row has one line, read against the ground on both its sides.
    ring: (read, name, ground) => {
      const line = read('border-color')
      if (line !== read('--bark-retro-lit') && line !== read('--bark-retro-danger')) throw new Error(`${name}: no ring, ${line}`)
      const images = splitTop(read('background-image'))
      const one = name.startsWith('menu row')
      if (images.length !== (one ? 9 : 15)) throw new Error(`${name}: not the mark it should have, ${images.length} layers`)
      const gap = rgba(inkOf(images[one ? 0 : 9]))
      if (gap[3] !== 1) throw new Error(`${name}: a gap that is seen through`)
      return Math.min(ratio(rgba(line), ground), ratio(rgba(line), gap))
    },
    more: [
      ['button', button(), ['rest', 'hover'], 'edge'],
      ['menu trigger', opener('menu-trigger'), ['rest', 'hover'], 'edge'],
      ['popover trigger', opener('popover-trigger'), ['rest', 'hover'], 'edge'],
      ['button, danger', button('data-variant="destructive"'), ['rest', 'hover'], 'edge'],
      ['menu', () => '<div data-read data-slot="menu-content"></div>', ['rest'], 'edge'],
      ['popover', () => '<div data-read data-slot="popover-content"></div>', ['rest'], 'edge'],
      ['field, wrong', field('data-invalid'), ['focus'], 'ring'],
      ['button, danger', button('data-variant="destructive"'), ['focus'], 'ring'],
      ['choice, chosen and off', choice('data-checked data-disabled'), ['rest'], 'words'],
      ['field, off', field('data-disabled'), ['rest'], 'words'],
    ],
  }

  it('alone it reaches its six parts and no slot that is not theirs, so any other part is as with no attribute', () => {
    for (const screen of Object.keys(SCREENS)) {
      const { look } = own(screen)
      const surface = page('<div data-surface="raised"></div>', 'data-look="retro"').body.firstElementChild
      const palette = look.matching(surface)
      expect(palette.length).toBeGreaterThan(0)
      expect(look.properties(surface).every((name) => name.startsWith('--bark-retro-'))).toBe(true)
      const wrong = []
      for (const part of parts) {
        const doc = page(part.example, 'data-look="retro"')
        const hit = [...doc.body.querySelectorAll('*')].filter((el) => look.matching(el).length)
        for (const el of hit) {
          // The row may set the same palette as a plain raised surface, and nothing else.
          if (el.matches('[data-slot="list-row"][data-surface="raised"]')) expect(look.matching(el)).toEqual(palette)
          else if (!RETRO_SLOTS.includes(el.dataset.slot)) wrong.push(`${screen}, ${part.name}: ${el.dataset.slot ?? el.localName}`)
        }
        if (LOOKED.includes(part.name)) expect(hit.length, `${screen}, ${part.name}`).toBeGreaterThan(3)
      }
      expect(wrong).toEqual([])
    }
  })
  it('changes no name of the sheet on a root but the corner, which is its own', () => {
    const doc = page('<div data-slot="popover-content" data-read></div>', 'data-look="retro"')
    const { look } = own('a mouse')
    const names = (el) => look.properties(el).filter((p) => /^--(ui-|bark-(?!clean-|retro-))/.test(p))
    expect(names(doc.documentElement).sort()).toEqual(['--bark-corner', '--bark-corner-step'])
    expect(names(doc.querySelector('[data-read]'))).toEqual([])
  })

  it('reads at 4.5:1 and marks at 3:1 on every ground of the look, in light and dark', () => {
    each((shape, scheme, where) => {
      const found = measure(lookOf(shape), `data-look="retro" data-color-scheme="${scheme}"`, RETRO)
      for (const kind of Object.keys(FLOOR)) expect(found.filter((f) => f.kind === kind).length, `${where}, ${kind}`).toBeGreaterThan(5)
      if (shape === 'folder') console.log(`the retro look, ${scheme}: ${found.length} read; lowest ${Object.keys(FLOOR).map((kind) => { const least = found.filter((f) => f.kind === kind).reduce((a, b) => (b.got < a.got ? b : a)); return `${kind} ${least.got.toFixed(2)}:1 (${least.name}, on ${least.ground})` }).join('; ')}`)
      expect(under(found), where).toEqual([])
    })
  }, 60_000)
  it('and in every skin on every surface, where the look gives the shape alone', () => {
    let read = 0
    for (const skin of skinNames(tokens)) for (const surface of SURFACES) for (const scheme of SCHEMES) {
      const found = measure(lookOf(), `data-look="retro" data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`, RETRO)
      read += found.length
      expect(under(found), `${skin}, ${surface}, ${scheme}`).toEqual([])
    }
    expect(read).toBeGreaterThan(CASES.length * SURFACES.length * 2)
  }, 60_000)
  const WEAKER = {
    ink: ['light-dark(#0a0a0a, #f2f2f2)', 'light-dark(#808080, #7c7c7c)', 'words'],
    soft: ['light-dark(#5a5a5a, #aaaaaa)', 'light-dark(#787878, #7c7c7c)', 'words'],
    danger: ['light-dark(#a81f1f, #ff8f8f)', 'light-dark(#cc3a3a, #c06060)', 'words'],
    'solid-ink': ['light-dark(#ffffff, #0a0a0a)', 'light-dark(#8a8a8a, #6a6a6a)', 'words'],
    edge: ['light-dark(#838383, #707070)', 'light-dark(#949494, #585858)', 'edge'],
    frame: ['light-dark(#6e6e6e, #929292)', 'light-dark(#949494, #585858)', 'edge'],
    mark: ['light-dark(#3d3d3d, #cfcfcf)', 'light-dark(#858585, #7c7c7c)', 'frame'],
    lit: ['light-dark(#0a0a0a, #f2f2f2)', 'light-dark(#949494, #545454)', 'ring'],
  }
  it('has colours to weaken', () => expect(Object.keys(WEAKER).length).toBeGreaterThan(0))
  for (const [name, [now, weak, kind]] of Object.entries(WEAKER))
    it(`is red when --bark-retro-${name} is made weaker`, () => {
      const line = `--bark-retro-${name}: ${now};`
      expect(base.split(line).length, `${line} stands once in the sheet`).toBe(2)
      const planted = base.replace(line, `--bark-retro-${name}: ${weak};`)
      for (const scheme of SCHEMES) expect(under(measure(lookOf('folder', 'a mouse', planted), `data-look="retro" data-color-scheme="${scheme}"`, RETRO)).filter((f) => f.startsWith(kind)).length, scheme).toBeGreaterThan(0)
    })
  it('an ordinary edge is seen at 3:1 on every ground, and is weaker than the frame of a menu and of what is chosen', () => {
    const ORDINARY = [button(), button('data-variant="destructive"'), opener('menu-trigger'), opener('popover-trigger'), field(), field('data-readonly')]
    each((shape, scheme, where) => {
      const of = (html) => get(html(''), { shape, scheme })
      expect(ORDINARY.length).toBeGreaterThan(0)
      for (const html of ORDINARY) {
        const it = of(html)
        const edge = it('border-color')
        expect(edge, where).toBe(it('--bark-retro-edge'))
        for (const name of RETRO.grounds) {
          const against = (ink) => ratio(rgba(ink), rgba(it(name)))
          expect(against(edge), `${where}, ${name}`).toBeGreaterThanOrEqual(3)
          for (const strong of [...PANELS.map(([, html]) => html), choice('data-checked'), bar('toggle', 'data-pressed'), field('data-invalid')]) expect(against(of(strong)('border-color')), `${where}, ${name}`).toBeGreaterThan(against(edge))
        }
      }
    })
    // A skin has one edge for both, on the look's own element and inside it.
    for (const skin of skinNames(tokens)) for (const [html, inside] of [[`data-skin="${skin}"`, (body) => body], ['', (body) => `<div data-skin="${skin}">${body}</div>`]]) for (const [name, body] of [['button', button()], ...PANELS]) {
      const it = get(inside(body('')), { html })
      expect(it('border-color'), `${skin}, ${name}`).toBe(it('--ui-input'))
    }
  }, 60_000)
  /** What tells where one is and where a thing ends, by shade alone: the step each stands off its ground. */
  const steps = (sheet, scheme) => {
    const read = at(lookOf('folder', 'a mouse', sheet), '<i data-read></i>', `data-look="retro" data-color-scheme="${scheme}"`)
    return [['chosen', 'window', 1.5], ['chosen', 'track', 1.25], ['hover', 'menu', 1.25], ['hair', 'window', 1.8], ['hair', 'menu', 1.8], ['slab', 'window', 1.2]]
      .map(([a, b, floor]) => [`${a} on ${b}, ${scheme}`, ratio(rgba(read(`--bark-retro-${a}`)), rgba(read(`--bark-retro-${b}`))), floor]).filter(([, got, floor]) => !(got >= floor)).map(([name]) => name)
  }
  it('only in dark the passive lines step back from the frame, still 1.8:1 on the window and menu', () => {
    const css = readFileSync(join(import.meta.dirname, '..', 'build', 'look-page.css'), 'utf8')
    const look = lookOf('folder', 'a mouse', base + '\n' + css)
    for (const scheme of SCHEMES) {
      const doc = parser.parseFromString(renderLookPage('retro'), 'text/html')
      doc.documentElement.setAttribute('data-color-scheme', scheme)
      const read = (prop) => look.colour(doc.documentElement, prop)
      const line = read('--lp-line')
      expect(read('--bark-retro-hair')).toBe(scheme === 'dark' ? '#4d4d4d' : '#bdbdbd')
      for (const slot of ['toolbar-separator', 'menu-separator'])
        expect(look.colour(doc.querySelector(`[data-slot="${slot}"]`), 'background-color'), slot).toBe(line)
      for (const ground of ['window', 'menu']) {
        const step = ratio(rgba(line), rgba(read(`--bark-retro-${ground}`)))
        expect(step, ground).toBeGreaterThanOrEqual(1.8)
        if (scheme === 'dark') expect(step, ground).toBeLessThan(2)
        else expect(line).toBe(read('--bark-retro-hair'))
      }
    }
  })
  it('what is chosen, the row under the hand and the lines are seen in the dark as in the light, and red when they fade', () => {
    for (const scheme of SCHEMES) expect(steps(base, scheme)).toEqual([])
    for (const [now, faint, says] of [
      ['--bark-retro-chosen: light-dark(#cfcfcf, #3d3d3d);', '--bark-retro-chosen: light-dark(#eaeaea, #151515);', 'chosen on window'],
      ['--bark-retro-hover: light-dark(#dedede, #303030);', '--bark-retro-hover: light-dark(#f4f4f4, #1c1c1c);', 'hover on menu'],
      ['--bark-retro-hair: light-dark(#bdbdbd, #4d4d4d);', '--bark-retro-hair: light-dark(#e0e0e0, #141414);', 'hair on menu'],
    ]) {
      expect(base.split(now).length, now).toBe(2)
      for (const scheme of SCHEMES) expect(steps(base.replace(now, faint), scheme)).toContain(`${says}, ${scheme}`)
    }
  })

  it('a control has its own height for a pointer, and for a finger 44px of its own or 38 in a box of 44', () => {
    for (const shape of Object.keys(SHAPES)) for (const [name, html, prop, high, finger = 44] of EVERY) {
      expect(px(get(html(''), { shape })(prop)), `${shape}, ${name}`).toBe(high)
      expect(px(get(html(''), { shape, screen: 'a finger' })(prop)), `${shape}, ${name}, a finger`).toBe(finger)
    }
    for (const shape of Object.keys(SHAPES)) {
      expect(px(get(field()(''), { shape, screen: 'a finger' })('font-size'))).toBe(16)
      for (const [name, html] of EVERY.filter(([n]) => !/field|close|small|main/.test(n))) expect(px(get(html(''), { shape })('font-size')), `${shape}, ${name}`).toBe(14)
    }
  }, 60_000)
  const HOSTS = [
    ['segmented-control', '<span data-read data-slot="segmented-control"><span id="in" data-slot="segmented-control-item" data-unchecked>Web</span></span>'],
    ['toolbar', '<span data-read data-slot="toolbar"><button id="in" data-slot="toolbar-button">Link</button></span>'],
    ['toolbar-group', '<span data-slot="toolbar"><span data-read data-slot="toolbar-group"><button id="in" data-slot="toggle">Bold</button></span></span>'],
  ]
  it('a choice and a row of tools are as high as the buttons beside them, 36 and 44px, and each box in them is pressed at 44', () => {
    for (const shape of Object.keys(SHAPES)) for (const [screen, high] of [['a mouse', 36], ['a finger', 44]]) for (const [name, html] of HOSTS) {
      const doc = page(html, 'data-look="retro"')
      const [host, box] = [doc.querySelector('[data-read]'), doc.getElementById('in')].map((el) => (prop) => lookOf(shape, screen).colour(el, prop))
      const at = `${shape}, ${screen}, ${name}`
      if (name !== 'toolbar-group') expect(px(box('height')) + 2 * px(host('padding')) + 2 * px(host('border-width')), at).toBe(high)
      // What does not fit goes on a new line, and the lines stand 44px apart under a finger.
      expect(host('flex-wrap'), at).toBe('wrap')
      expect(px(box('height')) + px(host('row-gap')), at).toBe(screen === 'a finger' ? 44 : 32)
    }
    // The reach is a pseudo-element, which the cascade above does not read, so the sheet is asked.
    const reach = (screen) => own(screen).rules.filter((r) => ofRetro(r) && r.selector.endsWith('::after'))
    expect(reach('a mouse')).toEqual([])
    const [rule, ...more] = reach('a finger')
    expect(more).toEqual([])
    for (const slot of ['segmented-control-item', 'toggle', 'toolbar-button', 'toolbar-link']) expect(rule.selector).toContain(`[data-slot="${slot}"]`)
    const said = Object.fromEntries(rule.decls.map((d) => [d.prop, d.value]))
    expect(said).toMatchObject({ position: 'absolute', content: '""', 'inset-inline': '0' })
    const inside = 38 - 2 // what lies inside the border of a box of 38, which is what the inset counts from
    const inset = px(said['inset-block'].replace('var(--bark-retro-touch)', '2.75rem').replace('100%', `${inside}px`))
    expect(inside - 2 * inset).toBe(44)
  })
  it('a box in a choice is as wide as its own word, never one width for all', () => {
    for (const shape of Object.keys(SHAPES)) for (const screen of ['a mouse', 'a finger']) for (const more of ['data-checked', 'data-unchecked']) {
      const it = get(choice(more)(''), { shape, screen })
      expect(it('flex'), `${shape}, ${screen}`).toBe('1 0 auto')
      expect([it('width'), it('max-width'), it('flex-shrink')], `${shape}, ${screen}`).toEqual([undefined, undefined, undefined])
    }
  })
  it('what stands side by side is one box: a button, and what opens a menu or a popover, are the same in every state', () => {
    const PROPS = ['height', 'padding-inline', 'font-size', 'font-weight', 'line-height', 'border-color', 'background-color', 'color', 'border-radius', 'clip-path', ...DRAWN, 'box-shadow', 'transition']
    expect(PROPS.length).toBeGreaterThan(0)
    each((shape, scheme, where) => {
      for (const more of ['', 'data-variant="solid"', 'data-variant="ghost"', 'data-variant="destructive"', 'data-disabled']) for (const pin of Object.values(PIN)) {
        const [a, ...others] = ['button', 'menu-trigger', 'popover-trigger'].map((slot) => { const read = get(opener(slot, more)(pin), { shape, scheme }); return PROPS.map((p) => read(p)) })
        for (const b of others) expect(b, `${where}, ${more}, ${pin}`).toEqual(a)
      }
    })
  }, 60_000)
  const length = (text, all) => { const value = px(text.replaceAll('100%', `${all}px`)); if (!Number.isFinite(value)) throw new Error(`no length: ${text}`); return value }
  /** The layers of a background on a box of W by H inside its border, first on top, as [colour, holds(x, y)]. */
  const layersOf = (read, W, H) => {
    const border = px(read('border-width'))
    const images = splitTop(read('background-image'))
    const of = (prop) => { const all = splitTop(read(`background-${prop}`)); return (i) => all[i % all.length] }
    const [at, size, repeat, origin, clip] = [of('position'), of('size'), of('repeat'), of('origin'), of('clip')]
    return images.map((image, i) => {
      const [from, to] = [origin(i), clip(i)].map((name) => ({ 'border-box': 0, 'padding-box': border })[name])
      if (from === undefined || to === undefined) throw new Error(`a box the test cannot read: ${origin(i)}, ${clip(i)}`)
      const axes = [W, H].map((all, k) => {
        const area = all - 2 * from
        const long = length(splitTop(size(i), ' ')[k], area)
        const place = splitTop(at(i), ' ')[k]
        if (place.includes('%')) throw new Error(`a place the test cannot read: ${place}`)
        const start = from + length(place, area)
        const over = repeat(i) === 'repeat' || repeat(i) === (k ? 'repeat-y' : 'repeat-x')
        return (n) => n >= to && n < all - to && (over ? long > 0 : n >= start && n < start + long)
      })
      return [inkOf(image), (x, y) => axes[0](x) && axes[1](y)]
    })
  }
  /** The outline of a box with the sheet's own knit corner, which is a clip-path. */
  const clipOf = (read, W, H) => {
    const pts = splitTop(/^polygon\(([^]*)\)$/.exec(read('clip-path').trim())[1]).map((p) => splitTop(p, ' ').map((v, k) => length(v, k ? H : W)))
    return (x, y) => {
      let is = false
      for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
        const [[a, b], [c, d]] = [pts[i], pts[j]]
        if (b > y + 0.5 !== d > y + 0.5 && x + 0.5 < ((c - a) * (y + 0.5 - b)) / (d - b) + a) is = !is
      }
      return is && x >= 0 && y >= 0 && x < W && y < H
    }
  }
  /** The outline the sheet gives a button with no look, in one knit corner. */
  const knit = (shape, corner, W, H) => clipOf(at(lookOf(shape), button()(''), corner), W, H)
  /** What is painted at each pixel of the box: the first layer that holds it and is seen; undefined is the ground behind. */
  const paintOf = (read, W, H) => {
    const layers = layersOf(read, W, H).filter(([ink]) => ink !== 'transparent')
    return (x, y) => layers.find(([, holds]) => holds(x, y))?.[0]
  }
  /** Whether a pixel of the shape lies within w of its outside, corner to corner too. */
  const near = (inside, x, y, w) => { for (let dy = -w; dy <= w; dy++) for (let dx = -w; dx <= w; dx++) if (!inside(x + dx, y + dy)) return true; return false }
  /** How many pixels of the box, corners and all, are not what `want(x, y)` says. */
  const wrongIn = (W, H, got, want) => { let wrong = 0; for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) if (got(x, y) !== want(x, y)) wrong++; return wrong }
  /** A box at rest and under the keys, pixel for pixel: outside the knit outline nothing; then a line of its border's width
      and the fill, or 1px of line, 2 of the ground, 2 of line and the fill. */
  const wrongAt = (read, cut, W, H, keys) => {
    const thick = px(read('border-width'))
    const [line, fill, ground] = ['border-color', 'background-color', '--bark-retro-ground'].map((p) => read(p))
    const want = keys
      ? (x, y) => (near(cut, x, y, 1) ? line : near(cut, x, y, 3) ? ground : near(cut, x, y, 5) ? line : fill)
      : (x, y) => (near(cut, x, y, thick) ? line : fill)
    return wrongIn(W, H, paintOf(read, W, H), (x, y) => (cut(x, y) ? want(x, y) : undefined))
  }
  const SIZES = [[71, 36], [30, 30]]
  const three = (ink) => Array(3).fill(`linear-gradient(${ink} 0 0)`)

  it('paints the outline the sheet cuts, pixel for pixel, in every knit corner, and nothing in the corners themselves', () => {
    for (const shape of Object.keys(SHAPES)) for (const [corner, deep] of CORNERS) {
      const it = get(button()(''), { shape, html: corner })
      expect(px(it('--bark-corner')), corner).toBe(deep)
      for (const [W, H] of SIZES) {
        const [cut, paint] = [knit(shape, corner, W, H), paintOf(it, W, H)]
        let gone = 0
        for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
          expect(paint(x, y) !== undefined, `${shape}, ${corner}, ${x} ${y} of ${W} by ${H}`).toBe(cut(x, y))
          if (!cut(x, y)) gone++
        }
        // In each of four corners 2 by the depth, and what is left of the depth by 2.
        expect(gone, `${shape}, ${corner}`).toBe(deep ? 4 * (2 * deep + 2 * (deep - 2)) : 0)
      }
    }
  }, 60_000)
  it('one line on every box at rest, a double one under the keys, and one of 2px on a row, each whole at every step, in every knit corner', () => {
    for (const shape of Object.keys(SHAPES)) for (const [corner] of CORNERS) {
      for (const state of ['', PIN.focus]) for (const [name, html] of [...LINED, ...ROWS]) {
        // Every box is held to the button here, value for value, and the button is drawn below. A row is the button at rest,
        // under the keys too, in a border of 2px.
        const row = ROWS.some(([n]) => n === name)
        const pin = row ? '' : state
        const [it, same] = [get(html(state), { shape, html: corner }), get(button()(pin), { shape, html: corner })]
        const where = `${shape}, ${corner}, ${name}, ${state}`
        expect(px(it('border-width')), where).toBe(row ? 2 : 1)
        for (const prop of [...DRAWN.filter((p) => p !== 'background-image'), 'border-radius']) expect(it(prop), `${where}, ${prop}`).toBe(same(prop))
        const [fill, line, ground] = ['--bark-retro-box-bg', '--bark-retro-box-edge', '--bark-retro-ground'].map((p) => three(it(p)))
        expect(splitTop(it('background-image')), where).toEqual((pin ? [fill, ground, line, ground, line] : [fill, line, fill]).flat())
      }
      for (const [W, H] of SIZES) {
        for (const pin of ['', PIN.focus]) expect(wrongAt(get(button()(pin), { shape, html: corner }), knit(shape, corner, W, H), W, H, Boolean(pin)), `${shape}, ${corner}, ${W} by ${H}, ${pin}`).toBe(0)
        for (const [name, html] of ROWS) expect(wrongAt(get(html(PIN.focus), { shape, html: corner }), knit(shape, corner, W, H), W, H, false), `${shape}, ${corner}, ${W} by ${H}, ${name}`).toBe(0)
      }
    }
  }, 120_000)
  it('is red with any one of the three rectangles taken away, at rest and under the keys', () => {
    for (const [name, end] of [['size', ['100% calc(100% - 2 * var(--bark-retro-c)),', 'calc(100% - 2 * var(--bark-retro-s)) calc(100% - 2 * var(--bark-retro-s)),', 'calc(100% - 2 * var(--bark-retro-c)) 100%;']], ['size-4', ['calc(100% - 8px) calc(100% - 2 * var(--bark-retro-c) - 8px),', 'calc(100% - 2 * var(--bark-retro-s) - 8px) calc(100% - 2 * var(--bark-retro-s) - 8px),', 'calc(100% - 2 * var(--bark-retro-c) - 8px) calc(100% - 8px);']]]) for (const size of end) {
      expect(base.split(size).length, `${size} stands once in the sheet`).toBe(2)
      const planted = base.replace(size, `0px 0px${size.at(-1)}`)
      const read = at(lookOf('folder', 'a mouse', planted), button()(PIN.focus), 'data-look="retro" data-color-scheme="light"')
      expect(wrongAt(read, knit('folder', '', 71, 36), 71, 36, true), `${name}, ${size}`).toBeGreaterThan(0)
      if (name === 'size') expect(wrongAt(at(lookOf('folder', 'a mouse', planted), button()(''), 'data-look="retro" data-color-scheme="light"'), knit('folder', '', 71, 36), 71, 36, false), size).toBeGreaterThan(0)
    }
  })
  it('nothing cuts a box: no mask and no clip-path, and no border or plain fill in its corners, in the sheet for tools too', () => {
    // A mask or a clip-path has steps between the pixels at 1.25 to the px, and a mask cuts off what reaches out to be pressed.
    // That a line is as thick on every side on the screen is measured in the pictures (build/look-shots.mjs, uneven).
    const lifted = cascade(spell(readSheet(pinStates(toolsSheet([[base, null], [tools, 'tools']])))))
    for (const [name, html] of [...LINED, ...ROWS]) for (const pin of ['', PIN.focus]) for (const [kind, it] of [
      ...Object.keys(SHAPES).map((shape) => [shape, bare(lookOf(shape), html(pin), 'data-look="retro"')]),
      // A part with a surface of its own has its ground painted by that sheet wherever a fill says transparent.
      ['tools', bare(lifted, `<div data-barkui data-look="retro">${html(`${pin} data-surface="raised"`)}</div>`, '')],
    ]) {
      const where = `${name}, ${pin}, ${kind}`
      expect([it('mask-image') ?? it('mask') ?? 'none', it('clip-path'), it('border-radius')], where).toEqual(['none', 'none', '0'])
      expect([it('border-color'), it('background-color')], where).toEqual(['transparent', '#0000'])
      const double = pin && !ROWS.some(([n]) => n === name)
      const [fill, line] = [Array(3).fill('padding-box'), Array(3).fill('border-box')]
      // The line's place is the border's, so the border alone says how thick it is.
      for (const prop of ['origin', 'clip']) expect(splitTop(it(`background-${prop}`)), where).toEqual((double ? [fill, fill, fill, fill, line] : [fill, line, line]).flat())
      // What must reach both ends of a side is repeated, not measured.
      expect(splitTop(it('background-repeat')).slice(-3), where).toEqual(['repeat-x', 'no-repeat', 'repeat-y'])
    }
  }, 60_000)
  /** Every box that is filled, in every state that changes its fill. */
  const FILLS = [
    ...[...CUT, ...PANELS],
    ...['data-variant="solid"', 'data-variant="ghost"', 'data-variant="destructive"', 'data-open', 'data-disabled', 'data-variant="ghost" data-disabled'].map((more) => [`button, ${more}`, button(more)]),
    ...['data-readonly', 'data-disabled', 'data-invalid'].map((more) => [`field, ${more}`, field(more)]),
    ...['data-checked data-disabled', 'data-unchecked data-readonly', 'data-unchecked data-disabled'].map((more) => [`choice, ${more}`, choice(more)]),
    ...['data-pressed data-disabled', 'data-disabled'].map((more) => [`toggle, ${more}`, bar('toggle', more)]),
    ...['data-highlighted', 'data-destructive data-highlighted', 'data-disabled', 'data-open'].map((more) => [`row, ${more}`, row(more)]),
  ]
  /** The boxes whose rectangles would be seen through one another: a fill, or a ground under the keys, that is not solid, and a
      line with no fill inside it. */
  const seenThrough = (look, html) => {
    let read = 0
    const wrong = []
    for (const [name, body] of FILLS) for (const [state, pin] of Object.entries(PIN)) {
      const images = splitTop(at(look, body(pin), html)('background-image')).map(inkOf)
      const [fill, under, line] = images.length === 15 ? [images[0], images[3], images[14]] : [images[0], undefined, images[3]]
      const alpha = (ink) => rgba(ink)[3]
      read++
      if (![0, 1].includes(alpha(fill)) || ![0, 1].includes(alpha(line)) || (under && alpha(under) !== 1) || (alpha(fill) === 0 && alpha(line) === 1 && !under)) wrong.push(`${name}, ${state}: ${fill} in ${line}`)
    }
    return { read, wrong }
  }
  it('every fill of the look is solid, in light and dark, in every skin on every surface, and red when one is not', () => {
    for (const scheme of SCHEMES) {
      const own = `data-look="retro" data-color-scheme="${scheme}"`
      for (const shape of Object.keys(SHAPES)) expect(seenThrough(lookOf(shape), own).wrong, `${shape}, ${scheme}`).toEqual([])
      for (const skin of skinNames(tokens)) for (const surface of SURFACES) {
        const { read, wrong } = seenThrough(lookOf(), `${own} data-skin="${skin}" data-surface="${surface}"`)
        expect(read).toBe(FILLS.length * 4)
        expect(wrong, `${skin}, ${surface}, ${scheme}`).toEqual([])
      }
      const now = '--bark-retro-chosen: light-dark(#cfcfcf, #3d3d3d);'
      expect(base.split(now).length).toBe(2)
      expect(seenThrough(lookOf('folder', 'a mouse', base.replace(now, '--bark-retro-chosen: hsl(0 0% 50% / 0.5);')), own).wrong.length).toBeGreaterThan(3)
    }
  }, 120_000)
  it('between and inside the lines of the keys is what the box stands on: the page, a popover, a menu, a choice, a toolbar', () => {
    const ghost = (s) => button('data-variant="ghost"')(s)
    const PLACES = [
      ['page', ghost, '--bark-retro-window'], ['page, the cross', close, '--bark-retro-window'],
      ['popover', (s) => `<div data-slot="popover-content">${ghost(s)}</div>`, '--bark-retro-menu'], ['popover, the cross', (s) => `<div data-slot="popover-content">${close(s)}</div>`, '--bark-retro-menu'],
      ['menu', row(), '--bark-retro-menu'], ['choice', choice('data-unchecked'), '--bark-retro-track'], ['toolbar', bar('toolbar-button'), '--bark-retro-window'],
      ['choice in a popover', (s) => `<div data-slot="popover-content">${choice('data-unchecked')(s)}</div>`, '--bark-retro-track'], ['toolbar in a popover', (s) => `<div data-slot="popover-content">${bar('toggle')(s)}</div>`, '--bark-retro-window'],
    ]
    expect(PLACES.length).toBeGreaterThan(0)
    each((shape, scheme, where) => {
      for (const html of ['', 'data-skin="ember"', 'data-surface="inverse"']) for (const [name, body, ground] of PLACES) {
        const read = get(body(PIN.focus), { shape, scheme, html })
        const images = splitTop(read('background-image')).map(inkOf)
        // A row has one line and its ground inside that, said as a colour; the others say it twice and have no fill.
        const row = name === 'menu'
        if (!row) expect(images[0], `${where}, ${html}, ${name}`).toBe('transparent')
        for (const i of row ? [0] : [3, 9]) expect(images[i], `${where}, ${html}, ${name}`).toBe(read(ground))
        // And that is the fill of the box round it, as it is painted.
        const el = page(body(PIN.focus), `data-look="retro" data-color-scheme="${scheme}" ${html}`).querySelector('[data-read]')
        const round = el.parentElement.closest('[data-slot="popover-content"], [data-slot="menu-content"], [data-slot="segmented-control"], [data-slot="toolbar"]')
        if (round) expect(images[row ? 0 : 3], `${where}, ${html}, ${name}`).toBe(painted(lookOf(shape)).colour(round, 'background-color'))
      }
      // A part that has a surface of its own holds its boxes on that.
      const own = get(`<div data-slot="toolbar" data-surface="raised"><button data-read data-slot="toggle" ${PIN.focus}>Bold</button></div>`, { shape, scheme })
      expect(inkOf(splitTop(own('background-image'))[3]), where).toBe(own('--ui-background'))
    })
  }, 60_000)
  it('the chosen row of the sample page is the same box, painted the same', () => {
    const css = readFileSync(join(import.meta.dirname, '..', 'build', 'look-page.css'), 'utf8')
    const doc = parser.parseFromString(renderLookPage('retro'), 'text/html')
    const look = cascade(spell(readSheet([tokens, base, css].join('\n'))))
    const el = doc.querySelector('.lp-side a[aria-current]')
    const read = (prop) => look.colour(el, prop)
    expect([read('border-color'), read('background-color'), read('border-width'), read('mask-image')]).toEqual(['transparent', 'transparent', '1px', undefined])
    const [cut, paint, line, fill] = [knit('folder', '', 71, 36), paintOf(read, 71, 36), read('--lp-frame'), read('--lp-chosen')]
    expect(line).not.toBe(fill)
    // Its line is an ordinary edge, and its fill is paler than a chosen toggle's (below), so the heading is seen first.
    expect(line).toBe(read('--bark-retro-edge'))
    expect(wrongIn(71, 36, paint, (x, y) => (cut(x, y) ? (near(cut, x, y, 1) ? line : fill) : undefined))).toBe(0)
  })
  it('where the keys are is told from what is on without colour: two lines, or one and no grey, against one line and a fill', () => {
    /** The runs of paint on the way in from the middle of a side: how many times the line is met. */
    const lines = (it) => { const paint = paintOf(it, 71, 36); const runs = []; for (let y = 0; y < 12; y++) { const now = paint(35, y); if (runs.at(-1) !== now) runs.push(now) } return runs.filter((c) => c === it('border-color')).length }
    each((shape, scheme, where) => {
      const of = (html) => get(html, { shape, scheme })
      for (const html of [choice('data-checked'), bar('toggle', 'data-pressed')]) expect(lines(of(html(''))), where).toBe(1)
      for (const [name, html] of LINED) expect(lines(of(html(PIN.focus))), `${where}, ${name}`).toBe(2)
      expect(of(button()(PIN.focus))('background-color'), where).not.toBe(of(button()(''))('--bark-retro-chosen'))
      for (const [kind, html] of ROWS) for (const more of ['', 'data-destructive', 'data-disabled']) {
        const [keys, hand] = [PIN.focus, ''].map((pin) => of(html(`data-highlighted ${more} ${pin}`)))
        expect([lines(keys), lines(hand)], `${where}, ${kind}, ${more}`).toEqual([1, 0])
        // Inside the line is the menu as it is round the row: not what is chosen, nor what is under the hand.
        expect(keys('background-color'), `${where}, ${kind}, ${more}`).toBe(keys('--bark-retro-menu'))
        for (const grey of ['chosen', 'hover', 'press', 'danger-hover']) expect(keys('background-color'), `${where}, ${kind}, ${more}`).not.toBe(keys(`--bark-retro-${grey}`))
        if (more !== 'data-disabled') expect(hand('background-color'), `${where}, ${kind}, ${more}`).toBe(hand(more ? '--bark-retro-danger-hover' : '--bark-retro-hover'))
      }
    })
  }, 60_000)
  it('nothing of a menu or a popover is painted outside its stepped line, so its corners show the page, under the keys too', () => {
    each((shape, scheme, where) => {
      expect(PANELS.length).toBe(2)
      for (const [corner] of CORNERS) for (const [name, html] of PANELS) for (const pin of ['', PIN.focus]) {
        const it = get(html(pin), { shape, scheme, html: corner })
        const says = `${where}, ${corner}, ${name}, ${pin}`
        const own = bare(lookOf(shape), html(pin), `data-look="retro" data-color-scheme="${scheme}" ${corner}`)
        expect(['box-shadow', 'outline', 'filter', 'border-image'].map((p) => own(p) ?? 'none'), says).toEqual(['none', 'none', 'none', 'none'])
        expect([own('border-color'), own('background-color')], says).toEqual(['transparent', '#0000'])
        // What is inside the line is the box's own fill, and it is solid.
        expect([it('background-color'), rgba(it('background-color'))[3]], says).toEqual([it('--bark-retro-menu'), 1])
        expect(wrongAt(it, knit(shape, corner, 71, 36), 71, 36, Boolean(pin)), says).toBe(0)
      }
    })
  }, 60_000)
  it('a button at rest, what is open and what is chosen are three fills, each a plain step from the next, and red when two are one', () => {
    const OPENERS = ['menu-trigger', 'popover-trigger']
    expect(OPENERS.length).toBeGreaterThan(0)
    /** The steps that are too small to be seen, from rest to open and from open to chosen, by name. */
    const small = (sheet, shape, scheme) => {
      const fill = (html) => at(lookOf(shape, 'a mouse', sheet), html, `data-look="retro" data-color-scheme="${scheme}"`)('background-color')
      const window = rgba(at(lookOf(shape, 'a mouse', sheet), button()(''), `data-look="retro" data-color-scheme="${scheme}"`)('--bark-retro-window'))
      const off = (ink) => ratio(rgba(ink), window)
      const wrong = []
      for (const slot of OPENERS) for (const pin of ['', PIN.hover, PIN.focus]) for (const [name, chosen] of [['choice', choice('data-checked')], ['toggle', bar('toggle', 'data-pressed')]]) {
        const [rest, open, on] = [opener(slot)(''), opener(slot, 'data-open')(pin), chosen('')].map(fill)
        if (!(off(open) > off(rest) && ratio(rgba(open), rgba(rest)) >= 1.2)) wrong.push(`${slot}, open, ${pin}: not off its rest`)
        if (!(off(on) > off(open) && ratio(rgba(on), rgba(open)) >= 1.2)) wrong.push(`${slot}, open, ${pin}: not under a chosen ${name}`)
      }
      return wrong
    }
    each((shape, scheme, where) => {
      expect(small(base, shape, scheme), where).toEqual([])
      // Only while it is pressed is it the dark one, as any button is.
      for (const slot of OPENERS) {
        const down = get(opener(slot, 'data-open')(PIN.press), { shape, scheme })
        expect(down('background-color'), `${where}, ${slot}`).toBe(down('--bark-retro-press'))
      }
    })
    const now = '--bark-retro-slab: light-dark(#e6e6e6, #212121);'
    expect(base.split(now).length).toBe(2)
    for (const scheme of SCHEMES) {
      expect(small(base.replace(now, '--bark-retro-slab: light-dark(#cacaca, #444444);'), 'folder', scheme).join(), scheme).toContain('not under a chosen')
      expect(small(base.replace(now, '--bark-retro-slab: light-dark(#fafafa, #101010);'), 'folder', scheme).join(), scheme).toContain('not off its rest')
    }
  }, 60_000)
  it('the chosen row of the sample page is a pale fill, 1.25 to 1.4 to 1 on the window, over a row under the pointer and under a chosen toggle', () => {
    const css = readFileSync(join(import.meta.dirname, '..', 'build', 'look-page.css'), 'utf8')
    const look = cascade(spell(readSheet(pinStates([tokens, base, css].join('\n')))))
    for (const scheme of SCHEMES) {
      const doc = parser.parseFromString(renderLookPage('retro'), 'text/html')
      doc.documentElement.setAttribute('data-color-scheme', scheme)
      const [here, other] = ['.lp-side a[aria-current]', '.lp-side a:not([aria-current])'].map((s) => doc.querySelector(s))
      other.setAttribute('data-pin', 'hover')
      const [window, chosen, ink] = ['window', 'chosen', 'ink'].map((n) => rgba(look.colour(here, `--bark-retro-${n}`)))
      const [fill, hover] = [inkOf(splitTop(look.colour(here, 'background-image'))[0]), look.colour(other, 'background-color')].map(rgba)
      const off = (c) => ratio(c, window)
      expect(off(fill), scheme).toBeGreaterThanOrEqual(1.25)
      expect(off(fill), scheme).toBeLessThanOrEqual(1.4)
      expect(off(hover), scheme).toBeGreaterThan(1.1)
      expect(off(fill) / off(hover), scheme).toBeGreaterThan(1.1)
      expect(off(chosen) / off(fill), scheme).toBeGreaterThan(1.1)
      for (const ground of [fill, hover]) expect(ratio(ink, ground), scheme).toBeGreaterThanOrEqual(4.5)
    }
  })
  it('what is on has a fill and a frame of its own; the reversal is for the main action alone', () => {
    each((shape, scheme, where) => {
      const main = get(button('data-variant="solid"')(''), { shape, scheme })
      expect(ratio(rgba(main('background-color')), rgba(main('--bark-retro-window'))), where).toBeGreaterThan(12)
      for (const [html, beside] of [[bar('toggle', 'data-pressed'), bar('toggle')], [choice('data-checked'), choice('data-unchecked')]]) for (const pin of Object.values(PIN).slice(0, 3)) {
        const [is, not] = [html, beside].map((h) => get(h(pin), { shape, scheme }))
        expect([is('background-color'), is('border-color'), is('color')], where).toEqual(['chosen', 'mark', 'ink'].map((n) => is(`--bark-retro-${n}`)))
        expect(not('border-color'), where).toBe('transparent')
        expect(ratio(rgba(is('background-color')), rgba(is('--bark-retro-window'))), where).toBeLessThan(3)
      }
    })
  })
  it('disabled words, a disabled choice frame and a read-only edge clear 3:1 on their fills', () => {
    expect(EVERY.length).toBeGreaterThan(0)
    each((shape, scheme, where) => {
      for (const [name, html] of EVERY) {
        const off = get(html('data-disabled'), { shape, scheme })
        expect(off('opacity') ?? '1', `${where}, ${name}`).toBe('1')
        const fill = on(rgba(off('background-color')), rgba(off('--bark-retro-window')))
        expect(ratio(rgba(off('color')), fill), `${where}, ${name}`).toBeGreaterThanOrEqual(3)
      }
      for (const html of [choice('data-checked data-disabled'), bar('toggle', 'data-pressed data-disabled'), field('data-readonly')]) {
        const read = get(html(''), { shape, scheme })
        expect(ratio(rgba(read('border-color')), rgba(read('background-color'))), where).toBeGreaterThanOrEqual(3)
      }
    })
  })
  it('what can be chosen is in full ink, and what is off is pale with no edge: a field that is off is a slab, never an open box', () => {
    each((shape, scheme, where) => {
      const of = (html) => get(html, { shape, scheme })
      for (const [name, html] of [['choice', choice('data-unchecked')], ['toggle', bar('toggle')], ['tool', bar('toolbar-button')], ['link', bar('toolbar-link')], ['row', row()], ['button', button()], ['main', button('data-variant="solid"')], ['opener', opener('menu-trigger')]]) for (const pin of ['', PIN.hover, PIN.press]) {
        const [can, off] = [of(html('')), of(html(`data-disabled ${pin}`))]
        if (name !== 'main') expect(can('color'), `${where}, ${name}`).toBe(can('--bark-retro-ink'))
        expect(off('color'), `${where}, ${name}`).toBe(off('--bark-retro-off'))
        expect([off('border-color'), off('opacity') ?? '1'], `${where}, ${name}`).toEqual(['transparent', '1'])
        const ground = rgba(can('--bark-retro-window'))
        expect(ratio(rgba(can('--bark-retro-ink')), ground) / ratio(rgba(off('color')), ground), `${where}, ${name}`).toBeGreaterThan(3.5)
      }
      const [open, still, off] = ['', 'data-readonly', 'data-disabled'].map((s) => of(field()(s)))
      const both = (it) => [it('background-color'), it('border-color')]
      expect(both(open), where).toEqual([open('--bark-retro-well'), open('--bark-retro-edge')])
      expect(both(still), where).toEqual([open('--bark-retro-slab'), open('--bark-retro-edge')])
      expect(both(off), where).toEqual([open('--bark-retro-slab'), 'transparent'])
      expect([open, still, off].map((it) => it('color')), where).toEqual(['ink', 'ink', 'soft'].map((n) => open(`--bark-retro-${n}`)))
    })
  }, 60_000)
  it('red is in the words, never in a fill at rest, and the cross in a popover has no box', () => {
    each((shape, scheme, where) => {
      const red = get(button('data-variant="destructive"')(''), { shape, scheme })
      expect(['color', 'background-color', 'border-color'].map((p) => red(p)), where).toEqual(['danger', 'window', 'edge'].map((n) => red(`--bark-retro-${n}`)))
      const cross = get(close(''), { shape, scheme })
      expect(['color', 'background-color', 'border-color'].map((p) => cross(p)), where).toEqual([cross('--bark-retro-soft'), 'transparent', 'transparent'])
      const wrong = get(field('data-invalid')(PIN.focus), { shape, scheme })
      for (const prop of ['border-color', 'caret-color']) expect(wrong(prop), `${where}, ${prop}`).toBe(wrong('--bark-retro-danger'))
    })
    // Level with the title's first line, 16px down and 24px high, for a pointer and for a finger.
    for (const shape of Object.keys(SHAPES)) for (const [screen, high] of [['a mouse', 36], ['a finger', 44]]) {
      const it = get(close(''), { shape, screen })
      expect(['height', 'inset-block-start', 'inset-inline-end'].map((p) => px(it(p))), `${shape}, ${screen}`).toEqual([high, 28 - high / 2, 28 - high / 2])
    }
  })
  it('the mark of the keys leaves a row its room: 2px of line in its border, 11px to the words, and nothing moves', () => {
    for (const shape of Object.keys(SHAPES)) for (const kind of ['menu-item', 'menu-checkbox-item', 'menu-radio-item']) {
      const [rest, keys] = ['', `data-highlighted ${PIN.focus}`].map((s) => {
        const it = get(`<div data-slot="menu-content"><span data-read data-slot="${kind}" ${s}>Rename</span></div>`, { shape })
        return [px(it('border-width')), px(it('padding-inline')), px(it('padding-inline-start') ?? it('padding-inline')), px(it('min-height'))]
      })
      expect(rest, kind).toEqual([2, 11, kind === 'menu-item' ? 11 : 35, 32])
      expect(keys, kind).toEqual(rest)
    }
  })
  it('nothing takes time, so less motion is the same', () => {
    for (const screen of ['a mouse', 'less motion']) for (const shape of Object.keys(SHAPES)) for (const [name, html] of EVERY) expect(get(html(PIN.press), { shape, screen })('transition'), `${screen}, ${shape}, ${name}`).toBe('none')
  })
  it('a square page keeps its select and every other outside part square inside retro', () => {
    for (const shape of Object.keys(SHAPES)) {
      const look = lookOf(shape)
      const select = '<button data-slot="select-trigger"></button>'
      const inner = parts.filter((p) => !LOOKED.includes(p.name))
      expect(inner.some((p) => p.name === 'select')).toBe(true)
      const doc = page(box(['retro'], inner.map((p) => p.example).join('') + button()('')), 'data-corner="square"')
      expect(look.value(doc.querySelector('#in [data-slot="select-trigger"]'), '--bark-corner')).toBe('0px')
      const slots = doc.querySelectorAll('#in [data-slot]')
      expect(slots.length).toBeGreaterThan(0)
      for (const el of slots) for (const prop of ['--bark-corner', '--bark-corner-step'])
        expect(look.value(el, prop), el.dataset.slot).toBe('0px')
      expect(look.value(doc.querySelector('[data-read]'), '--bark-retro-c')).toBe('4px')
      for (const outer of ['', 'round', 'stitch', 'smooth']) {
        const other = page(box(['retro'], select), outer ? `data-corner="${outer}"` : '')
        expect(look.value(other.querySelector('button'), '--bark-corner'), outer).toBe('4px')
      }
    }
  })
  it('a data-corner on the same element, or nearer, is the one that shows; a smooth page farther out is not', () => {
    for (const shape of Object.keys(SHAPES)) for (const [name, html] of CUT.filter(([n]) => !/trigger|close|choice|segmented|toolbar/.test(n))) {
      const smooth = [at(lookOf(shape), html(PIN.focus), 'data-look="retro" data-corner="smooth"'), at(lookOf(shape), `<div data-corner="smooth">${html(PIN.focus)}</div>`, 'data-look="retro"')]
      for (const it of smooth) {
        expect([it('clip-path'), it('mask-image') ?? 'none', splitTop(it('background-image') ?? 'none').length], `${shape}, ${name}`).toEqual(['none', 'none', 1])
        expect(it('box-shadow'), `${shape}, ${name}`).toMatch(/^\s*0 0 0 2px/)
      }
      expect(at(lookOf(shape), `<div data-corner="round">${html('')}</div>`, 'data-look="retro"')('--bark-corner'), name).toBe('6px')
      const over = at(lookOf(shape), `<div data-look="retro">${html('')}</div>`, 'data-corner="smooth"')
      expect([splitTop(over('background-image')).length, over('--bark-corner'), over('border-radius')], `${shape}, ${name}`).toEqual([9, '4px', '0'])
    }
  }, 60_000)
  it('a skin keeps its colours and takes the shape', () => {
    for (const shape of Object.keys(SHAPES)) for (const skin of skinNames(tokens)) for (const it of [
      at(lookOf(shape), button()(''), `data-look="retro" data-skin="${skin}" data-color-scheme="light"`),
      at(lookOf(shape), `<div data-skin="${skin}">${button()('')}</div>`, 'data-look="retro" data-color-scheme="light"'),
    ]) expect([it('color'), it('background-color'), it('--bark-retro-solid'), px(it('height')), splitTop(it('background-image')).length], `${shape}, ${skin}`).toEqual([it('--ui-foreground'), it('--ui-background'), it('--ui-primary'), 36, 9])
  })
  it('a quiet piece of a retro page stays quiet', () => {
    const doc = page(`<div data-profile="quiet">${button()('')}</div>`, 'data-look="retro"')
    expect(own('a mouse').look.matching(doc.querySelector('[data-read]'))).toEqual([])
  })
  it('a part with a surface of its own is painted in it, in the folder and in the sheet for tools, and its words can be read there', () => {
    const lifted = cascade(spell(readSheet(pinStates(toolsSheet([[tokens, null], [readWebCss(), null], [base, null], ...parts.map((p) => [p.css, 'bark-parts']), [tools, 'tools']])))))
    let read = 0
    for (const surface of SURFACES) for (const scheme of SCHEMES) {
      const said = `data-surface="${surface}"`
      const word = '<button id="word" data-slot="segmented-control-item" data-unchecked>Web</button>'
      const BODIES = [
        ['a choice', `<div data-read data-slot="segmented-control" ${said}>${word}</div>`],
        ['a toolbar', `<div data-read data-slot="toolbar" ${said}><button id="word" data-slot="toggle">Bold</button></div>`],
        ['a group of tools', `<div data-slot="toolbar"><div data-read data-slot="toolbar-group" ${said}><button id="word" data-slot="toggle">Bold</button></div></div>`],
        ['a menu', `<div data-read data-slot="menu-content" ${said}><span id="word" data-slot="menu-item">Rename</span></div>`],
        ['a popover', `<div data-read data-slot="popover-content" ${said}><span id="word" data-slot="popover-description">Words</span></div>`],
        ...[['button', button(said)], ['ghost', button(`data-variant="ghost" ${said}`)], ['opener', opener('menu-trigger', said)], ['toggle', bar('toggle', said)], ['tool', bar('toolbar-button', said)], ['one answer', choice(`data-unchecked ${said}`)], ['row', row(said)]].map(([name, html]) => [name, html('id="word"')]),
      ]
      expect(BODIES.length).toBeGreaterThan(0)
      for (const [name, body] of BODIES) for (const [kind, look, html, whole] of [
        ...Object.keys(SHAPES).map((shape) => [shape, lookOf(shape), `data-look="retro" data-color-scheme="${scheme}"`, body]),
        ['tools', lifted, '', `<div data-barkui data-look="retro" data-color-scheme="${scheme}">${body}</div>`],
        // The root itself may be the part.
        ...(/^<(div|button) data-read data-slot="(?!toolbar-group)/.test(body) ? [['tools, the root', lifted, '', body.replace('data-read', `data-read data-barkui data-look="retro" data-color-scheme="${scheme}"`)]] : []),
      ]) {
        const doc = page(whole, html)
        const [el, words] = [doc.querySelector('[data-read]'), doc.getElementById('word')]
        const where = `${name}, ${kind}, ${surface}, ${scheme}`
        const { colour } = painted(look)
        const ground = colour(el, 'background-color')
        expect(ground, where).toBe(look.colour(el, '--ui-background'))
        const fill = rgba(colour(words, 'background-color') ?? 'transparent')
        expect(ratio(rgba(look.colour(words, 'color')), on(fill, rgba(ground))), where).toBeGreaterThanOrEqual(4.5)
        read++
      }
    }
    expect(read).toBeGreaterThan(SURFACES.length * SCHEMES.length * 36)
  }, 60_000)
  const file = (body, attrs = '') => `<ui-menubar data-slot="menubar"><ui-menu role="none">
    <ui-menu-trigger role="none"><button data-slot="menu-trigger" data-open ${attrs}>File</button></ui-menu-trigger>
    ${body}</ui-menu></ui-menubar>`
  const submenu = (s) => `<ui-menu-content data-slot="menu-content" data-open><ui-menu-sub>
    <ui-menu-sub-trigger data-read data-slot="menu-trigger" ${s}>Share</ui-menu-sub-trigger>
    </ui-menu-sub></ui-menu-content>`
  const end = (read) => ['width', 'style', 'color'].map((p) => read(`border-block-end-${p}`))
  it('Share in File has the shape and ink of a menu row, while File keeps the bar’s own shape', () => {
    const props = ['border-radius', 'clip-path', 'border-width', 'background-color', ...DRAWN, 'box-shadow', '--bark-retro-c', 'color', 'transition']
    const states = [PIN.focus, '', 'data-highlighted', 'data-open', 'data-open data-highlighted', 'data-disabled', PIN.hover, PIN.press, `data-highlighted ${PIN.focus}`]
    const corners = [['square', '0px'], ['round', '6px'], ['smooth', '0px']]
    const sheets = [...Object.keys(SHAPES).map((s) => lookOf(s)), cascade(spell(readSheet(pinStates(toolsFile('0.0.0-test', parts)))))]
    for (const list of [props, states, corners, SCHEMES]) expect(list.length).toBeGreaterThan(0)
    expect(sheets.length).toBeGreaterThan(1)
    for (const look of sheets) for (const scheme of SCHEMES) {
      const pageOf = (body, attrs = 'data-look="retro"') => page(`<div ${attrs}>${body}</div>`, `data-barkui data-corner="square" data-color-scheme="${scheme}"`)
      const read = (el, names = props) => names.map((p) => look.colour(el, p))
      for (const state of states) {
        const doc = pageOf(file(submenu(state)) + submenu(state) + row()(state))
        const [share, alone, item] = doc.querySelectorAll('[data-read]')
        expect(read(share), state).toEqual(read(item))
        expect(read(share), state).toEqual(read(alone))
        expect(look.value(share, '--bark-retro-c')).toBe('4px')
        expect(splitTop(look.value(share, 'background-image')).length).toBe(9)
        const top = file(submenu(''), 'data-read ' + state)
        const bar = (attrs) => pageOf(top, attrs).querySelector('button')
        const [inside, outside] = [bar('data-look="retro"'), bar('')]
        const names = [...new Set([...look.properties(inside), ...look.properties(outside)])]
        expect(names.length).toBeGreaterThan(0)
        expect(read(inside, names), state).toEqual(read(outside, names))
      }
      const body = file(submenu(PIN.focus))
      const corner = (html, attrs) => pageOf(html, attrs).querySelector('[data-read]')
      expect(look.value(corner(body, 'data-look="retro" data-corner="square"'), '--bark-retro-c')).toBe('0px')
      for (const [name, cut] of corners) {
        const el = corner(`<div data-corner="stitch"><div data-corner="${name}">${body}</div></div>`)
        expect(look.value(el, '--bark-retro-c'), name).toBe(cut)
        expect(look.value(el, 'clip-path'), name).toBe('none')
        if (name === 'smooth') expect(read(el, ['border-radius', 'background-image'])).toEqual(['0.375rem', 'none'])
        else expect(look.value(el, 'background-position')).toContain(`0 ${cut},`)
      }
    }
  }, 60_000)
  it('forced colours keep Share highlighted when focus enters its submenu', () => {
    const screen = 'forced colours'
    const sheets = [...Object.keys(SHAPES).map((s) => lookOf(s, screen)), cascade(spell(readSheet(pinStates(toolsFile('0.0.0-test', parts)), SCREENS[screen])))]
    expect(sheets.length).toBeGreaterThan(1)
    expect(SCHEMES.length).toBeGreaterThan(0)
    for (const look of sheets) for (const scheme of SCHEMES) {
      const read = (state) => at(look, file(submenu(state)), `data-barkui data-look="retro" data-color-scheme="${scheme}"`)
      const share = read('data-open data-highlighted')
      expect(['background-color', 'color', 'forced-color-adjust'].map((p) => share(p))).toEqual(['Highlight', 'HighlightText', 'none'])
      expect(read('data-disabled')('color')).toBe('GrayText')
    }
  })
  it('a declaration after nested media wins, and one before it loses', () => {
    const media = '@media (forced-colors: active) { outline: 2px solid Highlight; }'
    for (const [css, want] of [[`outline: none; ${media}`, '2px solid Highlight'], [`${media} outline: none;`, 'none']]) {
      const look = cascade(readSheet(`i { ${css} }`, SCREENS['forced colours']))
      expect(at(look, '<i data-read></i>')('outline'), css).toBe(want)
    }
  })
  it('a later border or bottom edge replaces the double line', () => {
    for (const [css, want] of [
      ['border: 1px solid transparent', ['1px', 'solid', 'transparent']],
      ['border-bottom: 1px solid transparent', ['1px', 'solid', 'transparent']],
      ['border-bottom-width: 0', ['0', 'double', 'currentColor']],
      ['border-bottom-style: none', ['3px', 'none', 'currentColor']],
      ['border-bottom-color: transparent', ['3px', 'double', 'transparent']],
    ]) {
      const look = cascade(spell(readSheet(`i { border-block-end: 3px double currentColor; ${css}; }`)))
      expect(end(at(look, '<i data-read></i>')), css).toEqual(want)
    }
  })
  it('physical borders replace the corresponding logical edges from left to right', () => {
    for (const [edge, side] of [['top', 'block-start'], ['left', 'inline-start'], ['right', 'inline-end']]) {
      const p = `border-${edge}`
      for (const css of [`${p}: 7px dotted red`, `${p}-width: 7px; ${p}-style: dotted; ${p}-color: red`]) {
        const look = cascade(spell(readSheet(`i { border: 1px solid transparent; ${css}; }`)))
        const read = at(look, '<i data-read></i>')
        expect(['width', 'style', 'color'].map((key) => read(`border-${side}-${key}`)), css).toEqual(['7px', 'dotted', 'red'])
      }
    }
  })
  it('forced colours mark read-only, invalid and open without relying on colour', () => {
    for (const shape of Object.keys(SHAPES)) {
      const read = (body) => get(body, { shape, screen: 'forced colours' })
      expect(read(field('data-readonly')(''))('border-style'), shape).toBe('dashed')
      const double = (body, padding, pin) => {
        const box = read(body)
        expect(end(box), body).toEqual(['3px', 'double', 'currentColor'])
        for (const side of ['block-start', 'inline-start', 'inline-end'])
          for (const key of ['width', 'style', 'color'])
            expect(box(`border-${side}-${key}`), body).toBe(box(`border-${key}`))
        expect([box('padding-block-start'), box('padding-block-end')], body).toEqual(padding.split(' '))
        if (pin) expect(px(box('outline-offset')), body).toBeLessThanOrEqual(-5)
      }
      for (const pin of [PIN.rest, PIN.focus]) {
        for (const part of [field('data-invalid'), opener('menu-trigger', 'data-open'), opener('popover-trigger', 'data-open')])
          double(part(pin), '2px 0', pin)
        const sub = submenu(`data-open data-highlighted ${pin}`)
        double(sub, '1px 0', pin)
        double(file(sub), '1px 0', pin)
      }
      const top = read(file(submenu('data-open data-highlighted'), 'data-read'))
      expect(end(top), shape).toEqual(['1px', 'solid', top('--ui-foreground')])
      for (const body of [field()(''), opener('menu-trigger')(''), opener('popover-trigger')('')])
        expect(end(read(body))[1], body).not.toBe('double')
    }
  })
  it('forced colours keep the ring inside each box and visible on highlighted rows including submenus', () => {
    const screen = 'forced colours'
    for (const shape of Object.keys(SHAPES)) {
      const ring = (name, body, ink, fill) => {
        const read = get(body, { shape, screen })
        expect([read('outline-width'), read('outline-style'), read('outline-color')], name).toEqual(['2px', 'solid', ink])
        expect(px(read('outline-offset')), name).toBeLessThanOrEqual(end(read)[1] === 'double' ? -5 : -2)
        if (fill) expect([read('background-color'), read('color'), read('forced-color-adjust')], name).toEqual([fill, ink, 'none'])
      }
      for (const [name, html] of [...LINED, ...ROWS]) {
        const chosen = name === 'choice, chosen' || name === 'format, on'
        ring(name, html(PIN.focus), chosen ? 'HighlightText' : 'Highlight')
      }
      for (const part of [field('data-invalid'), opener('menu-trigger', 'data-open'), opener('popover-trigger', 'data-open')])
        ring(part(''), part(PIN.focus), 'Highlight')
      for (const [name, html] of [...ROWS, ['File submenu', (s) => file(submenu(s))], ['choice', choice('data-checked')], ['toggle', bar('toggle', 'data-pressed')]])
        for (const open of ['', 'data-open']) ring(name, html(`data-highlighted ${open} ${PIN.focus}`), 'HighlightText', 'Highlight')
      ring('pressed and off', bar('toggle', 'data-pressed data-disabled')(PIN.focus), 'Canvas', 'GrayText')
    }
  })
  it('forced colours take the steps away, fill what is on and what is under the hand, and grey what is off', () => {
    const screen = 'forced colours'
    for (const shape of Object.keys(SHAPES)) {
      for (const [name, html] of [...CUT, ...PANELS]) for (const pin of ['', PIN.focus]) {
        const it = get(html(pin), { shape, screen })
        expect([it('clip-path'), it('mask-image') ?? 'none', it('background-image'), it('box-shadow')], `${shape}, ${name}`).toEqual(['none', 'none', 'none', 'none'])
        if (/-content$/.test(name)) expect(it('border-color'), name).not.toBe('transparent')
        if (pin) expect(it('outline'), `${shape}, ${name}`).toBe('2px solid Highlight')
      }
      for (const html of [choice('data-checked'), bar('toggle', 'data-pressed'), row('data-highlighted'), row('data-destructive data-highlighted')]) for (const pin of ['', PIN.hover, PIN.press]) {
        const it = get(html(pin), { shape, screen })
        expect(['background-color', 'color', 'forced-color-adjust'].map((p) => it(p)), `${shape}, ${html(pin)}`).toEqual(['Highlight', 'HighlightText', 'none'])
      }
      for (const kind of ['menu-item', 'menu-checkbox-item', 'menu-radio-item']) expect(get(`<div data-slot="menu-content"><span data-slot="${kind}" data-highlighted>Rename<span data-read data-slot="menu-shortcut">F2</span></span></div>`, { shape, screen })('color'), `${shape}, ${kind}`).toBe('HighlightText')
      for (const html of [choice('data-unchecked'), bar('toggle'), bar('toolbar-button'), row()]) expect(get(html(''), { shape, screen })('border-color')).toBe('Canvas')
      for (const html of [button(), button('data-variant="solid"'), opener('menu-trigger'), bar('toggle'), row(), field(), choice('data-unchecked'), choice('data-checked')]) expect(get(html('data-disabled'), { shape, screen })('color'), html('')).toBe('GrayText')
    }
  })
  it('in the sheet for tools it stays in the tools, and forced colours never paint words in the colour of their own fill', () => {
    const css = toolsSheet([[base, null], [tools, 'tools']])
    const calm = cascade(spell(readSheet(pinStates(css))))
    const doc = page(`<main>${button()('')}</main><div data-barkui data-look="retro">${button()('id="in"')}</div>`, 'data-look="retro"')
    expect([...doc.querySelectorAll('html, body, main, main *')].flatMap((el) => calm.matching(el).map((m) => m.rule.selector))).toEqual([])
    expect(px(calm.value(doc.getElementById('in'), '--bark-button-height'))).toBe(36)
    const forced = cascade(spell(readSheet(pinStates(css), SCREENS['forced colours'])))
    for (const html of [choice('data-checked data-disabled'), bar('toggle', 'data-pressed data-disabled'), choice('data-checked'), bar('toggle', 'data-pressed'), row('data-highlighted'), row('data-destructive data-highlighted')]) for (const pin of ['', PIN.hover, PIN.press]) {
      const it = at(forced, `<div data-barkui data-look="retro">${html(pin)}</div>`, '')
      const [ink, fill] = [it('color'), it('background-color')]
      expect(ink, html(pin)).toBeDefined()
      expect(fill, html(pin)).toBeDefined()
      expect(ink, html(pin)).not.toBe(fill)
    }
  })
})
