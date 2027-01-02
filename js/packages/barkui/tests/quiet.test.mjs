// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// The quiet profile, the smooth corner and the names both read (css/base.css, docs/decisions/0010-quiet-profile.md).
// Two halves: with no attribute nothing here reaches any part, so every app looks as it did; with data-profile="quiet"
// each control is read at rest, under the pointer, pressed, focused, chosen and off, in light and dark, from the folder
// (every part in its layer) and from the sheets one by one (parts in no layer), since apps load both.
// The look is computed, not drawn (dist-cascade.mjs); the browser check and the pictures see it drawn.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { beforeAll, describe as group, expect, it as test } from 'vitest'
import { paintedContrast } from '../../../../design/derive.mjs'
import { LAYERS } from '../build/dist.mjs'
import { inPartsLayer } from '../build/css-lint.mjs'
import { SURFACES } from '../build/page.mjs'
import { discoverParts } from '../build/parts.mjs'
import { pinStates, skinNames, tokensPath } from '../build/showroom.mjs'
import { readWebCss } from '../sdk/assets.mjs'
import { cascade, readSheet, splitTop } from './dist-cascade.mjs'
import { MOTION_NAMES } from './transition-contrast.mjs'

const tokens = readFileSync(tokensPath, 'utf8')
const base = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const added = base.slice(base.indexOf('/* The smooth corner, data-corner="smooth"'), base.indexOf('/* The keyframes parts may name'))
const parts = discoverParts()
// The walk over part counts (tests/counts.mjs) runs every test file forty times on copies of the button. The looks are
// the shipped parts' and the same each time, so there only what grows with the parts is read.
const [describe, it] = process.env.BARKUI_IN_WALK ? [() => {}, () => {}] : [group, test]
test('no part writes a time by hand', () => {
  for (const { name, css } of parts)
    for (const [, value] of css.matchAll(/^\s*transition: ([^;]+);/gm))
      if (value !== 'none') for (const move of value.split(', ')) expect(move, name).toMatch(/^[a-z-]+ var\(--bark-motion-(state|slide)\)$/)
})

const SHAPES = {
  folder: [tokens, LAYERS, readWebCss(), base, ...parts.map((p) => inPartsLayer(p.css))].join('\n'),
  'sheet by sheet': [readWebCss(), tokens, base, ...parts.map((p) => p.css)].join('\n'),
}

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
const sheets = new Map()
const lookOf = (shape, screen = {}) => {
  const key = `${shape} ${JSON.stringify(screen)}`
  if (!sheets.has(key)) sheets.set(key, spell(readSheet(pinStates(SHAPES[shape]), screen)))
  return cascade(sheets.get(key))
}
// One window reads every page: a window for each was most of this file's time.
const parser = new (new JSDOM('').window.DOMParser)()
const page = (body, html = 'data-profile="quiet"') => parser.parseFromString(`<!doctype html><html ${html}><body>${body}</body></html>`, 'text/html')

/** A length of the sheets in pixels at a 16px root. */
const px = (value) => {
  const js = value.replace(/calc\(/g, '(').replace(/(\d*\.?\d+)rem/g, '($1*16)').replace(/(\d*\.?\d+)px/g, '($1)')
  if (!/^[\d\s().*/+-]+$/.test(js)) throw new Error(`a length the test cannot read: ${value}`)
  return Function(`return ${js}`)()
}

const PIN = { rest: '', hover: 'data-pin="hover"', press: 'data-pin="hover active"', focus: 'data-pin="focus-visible"' }
const SCHEMES = ['light', 'dark']
const each = (run) => {
  for (const shape of Object.keys(SHAPES)) for (const scheme of SCHEMES) run(shape, scheme, `${shape}, ${scheme}`)
}
const quiet = (scheme, more = '') => `data-profile="quiet" data-color-scheme="${scheme}" ${more}`
const read = (shape, scheme, body, { more = '', screen } = {}) => {
  const doc = page(body, quiet(scheme, more))
  const look = lookOf(shape, screen)
  const el = doc.getElementById('it')
  const get = (prop) => look.colour(el, prop)
  return { fill: get('background-color'), edge: get('border-color'), ink: get('color'), weight: get('font-weight'), ring: look.value(el, 'box-shadow'), clip: get('clip-path'), image: get('background-image'), radius: get('border-radius'), pad: look.value(el, 'padding-inline'), token: (name) => look.colour(el, name), get, look, doc }
}

// The words: every control that is drawn as a word, as its markup says it, taking its state's attributes.
const WORDS = {
  button: (s) => `<button id="it" data-slot="button" ${s}>Undo</button>`,
  'ghost button': (s) => `<button id="it" data-slot="button" data-variant="ghost" ${s}>Undo</button>`,
  'menu trigger': (s) => `<button id="it" data-slot="menu-trigger" ${s}>More</button>`,
  'popover trigger': (s) => `<button id="it" data-slot="popover-trigger" ${s}>More</button>`,
  'dialog trigger': (s) => `<button id="it" data-slot="dialog-trigger" ${s}>Rename</button>`,
  'dialog close': (s) => `<button id="it" data-slot="dialog-close" ${s}>Cancel</button>`,
  'toggle, off': (s) => `<button id="it" data-slot="toggle" ${s}>Follow</button>`,
  'format toggle, off': (s) => `<span data-slot="toolbar"><button id="it" data-slot="toggle" ${s}>Italic</button></span>`,
  'format button': (s) => `<span data-slot="toolbar"><button id="it" data-slot="toolbar-button" ${s}>Link</button></span>`,
  'switch choice': (s) => `<span data-slot="segmented-control"><span id="it" data-slot="segmented-control-item" data-unchecked ${s}>Email</span></span>`,
}
const ONS = {
  toggle: (s) => `<button id="it" data-slot="toggle" data-pressed ${s}>Follow</button>`,
  'format toggle': (s) => `<span data-slot="toolbar"><button id="it" data-slot="toggle" data-pressed ${s}>Italic</button></span>`,
}

describe('with no attribute', () => {
  // Every element of every part against every loose rule is slow work on a busy machine, so each corner is a test of its
  // own. The sheet and the pages are read once, before them and on a limit of their own, so the first corner does not
  // pay for the reading; the matching keeps nothing in between.
  let everyPart
  beforeAll(() => {
    const sheet = readSheet(pinStates(base))
    const rules = sheet.rules.filter((r) => r.layer === null)
    const pages = parts.map((part) => {
      const doc = page(part.example, '')
      return { name: part.name, root: doc.documentElement, all: [...doc.querySelectorAll('*')] }
    })
    everyPart = { rules, loose: cascade({ ...sheet, rules }), pages }
  }, 30_000)
  for (const corner of [null, 'soft', 'stitch', 'round', 'square'])
    it(`not one rule of the profile or the smooth corner reaches any part, corner ${corner ?? 'unset'}`, () => {
      const { rules, loose, pages } = everyPart
      expect(rules.length).toBeGreaterThan(30)
      const reached = []
      let read = 0
      for (const { name, root, all } of pages) {
        if (corner) root.setAttribute('data-corner', corner)
        else root.removeAttribute('data-corner')
        for (const el of all) {
          read++
          for (const { rule } of loose.matching(el)) reached.push(`${name}, ${el.localName}: ${rule.selector}`)
        }
      }
      expect(read).toBeGreaterThan(1000)
      expect(reached).toEqual([])
    })
  it('the names hold the values the parts wrote by hand', () => {
    expect(MOTION_NAMES).toEqual({ '--bark-motion-hand': '0ms', '--bark-motion-state': '120ms ease-out', '--bark-motion-slide': '200ms ease-out', '--bark-motion-home': '250ms ease' })
    each((shape, scheme, at) => {
      const look = lookOf(shape)
      const doc = page('<button data-slot="button">Save</button><span data-slot="segmented-control-indicator"></span><input data-slot="input">', `data-color-scheme="${scheme}"`)
      expect(look.value(doc.querySelector('button'), 'font-weight'), at).toBe('500')
      expect(look.value(doc.querySelector('span'), 'transition'), at).toBe('top 200ms ease-out, left 200ms ease-out, width 200ms ease-out, height 200ms ease-out')
      expect(look.value(doc.querySelector('input'), 'transition'), at).toBe('border-color 120ms ease-out')
    })
  })
})

describe('words as buttons', () => {
  for (const [name, html] of Object.entries(WORDS)) {
    it(`${name}: no box at rest, a quiet fill under the pointer, a deeper one pressed, a ring outside it on focus`, () => {
      each((shape, scheme, at) => {
        const [rest, hover, press, focus] = Object.values(PIN).map((pin) => read(shape, scheme, html(pin)))
        for (const s of [rest, hover, press, focus]) {
          expect(s.ink, at).toBe(s.token('--ui-foreground'))
          expect(s.weight, at).toBe('400')
          expect(s.edge, at).toBe('transparent')
        }
        expect(rest.fill, at).toBe('transparent')
        expect(hover.fill, at).toBe(hover.token('--ui-muted-hover'))
        // A choice in a switch looks pressed only when it is chosen (the frame goes there), as with no profile.
        expect(press.fill, at).toBe(press.token(name === 'switch choice' ? '--ui-muted-hover' : '--ui-muted-pressed'))
        expect(focus.fill, at).toBe('transparent')
        expect(focus.ring.replace(/\s+/g, ' '), at).toBe(`0 0 0 2px ${focus.look.value(focus.doc.getElementById('it'), '--ui-background')}, 0 0 0 4px ${focus.look.value(focus.doc.getElementById('it'), '--ui-ring-border')}`)
        expect(focus.clip ?? 'none', at).toBe('none')
        expect(focus.image ?? 'none', at).toBe('none')
      })
    })
    it(`${name}: off, it is muted words and no box`, () => {
      each((shape, scheme, at) => {
        const off = read(shape, scheme, html('data-disabled disabled'))
        expect(off.ink, at).toBe(off.token('--ui-muted-foreground'))
        expect(off.fill, at).toBe('transparent')
        expect(off.edge, at).toBe('transparent')
        expect(off.get('opacity') ?? '1', at).toBe('1')
      })
    })
    it(`${name}: two of them side by side stand one word gap apart, letter to letter`, () => {
      each((shape, scheme, at) => {
        const { look, doc } = read(shape, scheme, html(''))
        const el = doc.getElementById('it')
        const between = /format/.test(name) ? 2 : 0
        expect(2 * (px(look.value(el, 'padding-inline')) + px(look.value(el, 'border-width'))) + between, at).toBe(20)
        if (between) expect(look.value(el.parentElement, 'gap'), at).toBe('2px')
        if (name === 'switch choice') expect(px(look.value(el.parentElement, 'gap')), at).toBe(0)
        expect(px(look.value(el, '--bark-word-gap')), at).toBe(20)
        expect(px(look.value(el, '--bark-group-gap')), at).toBe(40)
      })
    })
  }

  it('the element that carries the profile may itself be the button', () => {
    each((shape, scheme, at) => {
      const doc = page(`<button id="it" data-slot="button" data-profile="quiet">Undo</button><div data-profile="quiet"><button id="in" data-slot="button">Undo</button></div>`, `data-color-scheme="${scheme}"`)
      const look = lookOf(shape)
      for (const prop of ['background-color', 'border-color', 'color', 'font-weight', 'padding-inline', 'border-radius'])
        expect(look.colour(doc.getElementById('it'), prop), `${at}, ${prop}`).toBe(look.colour(doc.getElementById('in'), prop))
      expect(look.colour(doc.getElementById('it'), 'background-color'), at).toBe('transparent')
    })
  })
  it('a solid button keeps its fill, at rest, under the pointer and pressed, and off it is a muted word', () => {
    each((shape, scheme, at) => {
      for (const [state, fill] of [['rest', '--ui-primary'], ['hover', '--ui-primary-hover'], ['press', '--ui-primary-pressed'], ['focus', '--ui-primary']]) {
        const s = read(shape, scheme, `<button id="it" data-slot="button" data-variant="solid" ${PIN[state]}>Publish</button>`)
        expect(s.fill, `${at}, ${state}`).toBe(s.token(fill))
        expect(s.ink, `${at}, ${state}`).toBe(s.token('--ui-primary-foreground'))
      }
      const off = read(shape, scheme, '<button id="it" data-slot="button" data-variant="solid" data-disabled>Publish</button>')
      expect(off.fill, at).toBe('transparent')
      expect(off.ink, at).toBe(off.token('--ui-muted-foreground'))
    })
  })
  it('a destructive one keeps its colour in its words and shows its soft fill under the pointer', () => {
    each((shape, scheme, at) => {
      const [rest, hover] = ['rest', 'hover'].map((s) => read(shape, scheme, `<button id="it" data-slot="button" data-variant="destructive" ${PIN[s]}>Delete</button>`))
      expect(rest.fill, at).toBe('transparent')
      expect(rest.ink, at).toBe(rest.token('--bark-danger-text'))
      expect(hover.fill, at).toBe(hover.token('--bark-danger-soft-hover'))
    })
  })
  it('the next step is marked by its weight alone', () => {
    each((shape, scheme, at) => {
      for (const slot of ['button', 'menu-trigger']) expect(read(shape, scheme, `<button id="it" data-slot="${slot}" data-weight="strong">Check page</button>`).weight, at).toBe('600')
    })
    expect(lookOf('folder').value(page('<button data-slot="button" data-weight="strong">Go</button>', '').querySelector('button'), 'font-weight')).toBe('600')
  })
  it('an open trigger keeps the quiet fill, and an icon alone keeps its square', () => {
    each((shape, scheme, at) => {
      const open = read(shape, scheme, '<button id="it" data-slot="menu-trigger" data-open>More</button>')
      expect(open.fill, at).toBe(open.token('--ui-muted-hover'))
      const icon = read(shape, scheme, '<button id="it" data-slot="popover-close" aria-label="Close"><svg></svg></button>')
      expect(icon.fill, at).toBe('transparent')
      expect(icon.pad, at).not.toMatch(/--|\/ 2/)
    })
  })
  it('one switch or one menu trigger can be quiet alone, with data-variant="ghost"', () => {
    for (const shape of Object.keys(SHAPES)) {
      const doc = page('<button id="m" data-slot="menu-trigger" data-variant="ghost">More</button><button id="n" data-slot="menu-trigger">More</button><span id="s" data-slot="segmented-control" data-variant="ghost"></span>', '')
      const look = lookOf(shape)
      expect(look.value(doc.getElementById('m'), 'background-color')).toBe('transparent')
      expect(look.value(doc.getElementById('n'), 'background-color')).not.toBe('transparent')
      expect(look.value(doc.getElementById('s'), 'background-color')).toBe('transparent')
    }
  })
})

describe('what is chosen', () => {
  it('a switch has no track, and one thin frame round the choice', () => {
    each((shape, scheme, at) => {
      const { look, doc } = read(shape, scheme, '<span id="it" data-slot="segmented-control"><span data-slot="segmented-control-item" data-checked>Web</span><span data-slot="segmented-control-indicator"></span></span>')
      const track = doc.getElementById('it')
      const frame = doc.querySelector('[data-slot="segmented-control-indicator"]')
      expect(look.value(track, 'background-color'), at).toBe('transparent')
      expect(px(look.value(track, 'border-width')), at).toBe(0)
      expect(look.value(frame, 'background-color'), at).toBe('transparent')
      expect(look.value(frame, 'box-shadow'), at).toBe(`inset 0 0 0 1px ${look.value(frame, '--ui-muted-foreground')}`)
      expect(px(look.value(frame, 'border-radius')), at).toBe(6)
      expect(look.value(frame, 'transition'), at).toBe('top 200ms ease, left 200ms ease, width 200ms ease, height 200ms ease')
    })
  })
  for (const [name, html] of Object.entries(ONS))
    it(`a ${name} that is on has the frame and no fill of its own, and one that is off has no frame, in every state`, () => {
      each((shape, scheme, at) => {
        for (const [state, pin] of Object.entries(PIN)) {
          const on = read(shape, scheme, html(pin))
          expect(on.edge, `${at}, ${state}`).toBe(on.token('--ui-muted-foreground'))
          expect(on.token('--bark-corner-edge'), `${at}, ${state}`).toBe(on.edge)
          expect(on.ink, `${at}, ${state}`).toBe(on.token('--ui-foreground'))
          expect(on.fill, `${at}, ${state}`).toBe({ rest: 'transparent', focus: 'transparent', hover: on.token('--ui-muted-hover'), press: on.token('--ui-muted-pressed') }[state])
          expect(read(shape, scheme, WORDS[`${name}, off`](pin)).edge, `${at}, ${state}`).toBe('transparent')
        }
        const off = read(shape, scheme, html('data-disabled'))
        expect(off.edge, at).toBe(off.token('--ui-muted-foreground'))
        expect(off.fill, at).toBe('transparent')
      })
    })
  it('a row in a list keeps its fill, and has no frame', () => {
    each((shape, scheme, at) => {
      for (const slot of ['menu-item', 'select-item', 'combobox-item', 'autocomplete-item', 'trigger-menu-item', 'command-item']) {
        const row = read(shape, scheme, `<span id="it" data-slot="${slot}" data-highlighted>Heading</span>`)
        expect(row.fill, `${at}, ${slot}`).toBe(row.token('--bark-highlight'))
        expect(row.edge ?? 'transparent', `${at}, ${slot}`).toBe('transparent')
      }
    })
  })
  it('a field keeps its edge and its ground', () => {
    each((shape, scheme, at) => {
      for (const slot of ['input', 'textarea', 'password-input-control', 'select-trigger', 'combobox-input', 'autocomplete-input', 'number-input-control']) {
        const field = read(shape, scheme, `<input id="it" data-slot="${slot}">`)
        expect(field.edge, `${at}, ${slot}`).toBe(field.token('--ui-input'))
        expect(field.fill, `${at}, ${slot}`).toBe(field.token('--ui-background'))
      }
    })
  })
})

const SKINS = skinNames(tokens)
it('reads at 4.5:1 and marks at 3:1 in every skin, scheme and surface, on the paper too', () => {
  const under = []
  let count = 0
  const look = lookOf('folder')
  const ratio = (el, ink, ground) => paintedContrast(look.colour(el, ink), look.colour(el, ground))
  for (const skin of [null, ...SKINS]) for (const surface of [null, ...SURFACES]) for (const scheme of SCHEMES) {
    const doc = page(`<div id="it" ${surface ? `data-surface="${surface}"` : ''}></div>`, quiet(scheme, skin ? `data-skin="${skin}"` : ''))
    const el = doc.getElementById('it')
    for (const [ink, ground, floor] of [
      ...['--ui-background', '--ui-muted-hover', '--ui-muted-pressed'].map((g) => ['--ui-foreground', g, 4.5]),
      ['--ui-muted-foreground', '--ui-background', 4.5],
      ['--bark-danger-text', '--ui-background', 4.5],
      ...['--ui-background', '--ui-muted-hover', '--ui-muted-pressed'].map((g) => ['--ui-muted-foreground', g, 3]),
      ['--ui-ring-border', '--ui-background', 3],
      ['--ui-input', '--ui-background', 3],
      ['--ui-primary', '--ui-background', 3],
    ]) {
      count++
      const got = ratio(el, ink, ground)
      if (got < floor) under.push(`${skin ?? 'no skin'}/${surface ?? 'the page'}/${scheme}: ${ink} on ${ground} ${got.toFixed(2)}:1, under ${floor}`)
    }
  }
  expect(count).toBe((SKINS.length + 1) * (SURFACES.length + 1) * 2 * 11)
  expect(under).toEqual([])
})

for (const shape of Object.keys(SHAPES)) for (const invalid of ['', 'data-invalid']) {
  for (const target of ['button', 'input'])
    it(`the combobox ${target} keeps its knit edge on focus, ${shape}, ${invalid || 'valid'}`, () => {
      const look = lookOf(shape)
      for (const pin of ['focus-visible', 'focus-visible hover']) {
        const doc = page(`<div data-combobox-row><input data-slot="combobox-input" ${invalid}><button data-slot="combobox-trigger"></button></div>`, '')
        const el = doc.querySelector(target)
        el.setAttribute('data-pin', pin)
        const ink = look.value(el, invalid ? '--bark-danger-text' : '--ui-ring-border')
        expect(ink).toBeDefined()
        expect.soft(look.value(el, 'border-radius')).toBe('0')
        expect.soft(look.value(el, 'border-color')).toBe(ink)
        expect.soft(look.value(el, 'background-image')).toContain(`linear-gradient(${ink} 0 0)`)
      }
    })
}

describe('the smooth corner', () => {
  const lists = [...base.matchAll(/:(?:where|is)\(\s*((?:\[data-slot="[^"]+"\][^,)]*,\s*)+\[data-slot="[^"]+"\][^,)]*?)\s*\)/g)].map((m) => splitTop(m[1]))
  const boxes = lists[0].map((s) => [...s.matchAll(/data-slot="([\w-]+)"/g)].map((m) => m[1]))
  const nest = (slots) => slots.reduceRight((inner, slot, i) => `<span ${i === slots.length - 1 ? 'id="it" data-pin="focus-visible"' : ''} data-slot="${slot}">${inner}</span>`, '')
  const at = (html, slots, shape = 'folder') => {
    const doc = page(slots, html)
    const look = lookOf(shape)
    const el = doc.getElementById('it')
    return { clip: look.value(el, 'clip-path'), radius: look.value(el, 'border-radius'), image: look.value(el, 'background-image'), ring: look.value(el, 'box-shadow') }
  }
  // Every box in both shapes, by the corner and by the profile, is slow work on a busy machine, so each pair is a test.
  for (const shape of Object.keys(SHAPES)) for (const html of ['data-corner="smooth"', 'data-profile="quiet"'])
    it(`is on every knit box: 6px, no cut, no stitches, and the ring outside the box, ${shape}, ${html}`, () => {
      expect(boxes.length).toBe(17)
      for (const slots of boxes) {
        const s = at(html, nest(slots), shape)
        const where = slots.join(' ')
        expect(s.clip, where).toBe('none')
        expect(s.image, where).toBe('none')
        expect(px(s.radius), where).toBe(6)
        expect(s.ring.replace(/\s+/g, ' '), where).toMatch(/^0 0 0 2px .+, 0 0 0 4px /)
      }
    })
  it('gives the nearest corner the last word, in both directions and on the box itself', () => {
    const button = '<button id="it" data-slot="button">Save</button>'
    expect(at('data-corner="smooth"', `<div data-corner="soft">${button}</div>`).clip).toMatch(/^polygon/)
    expect(at('data-corner="soft"', `<div data-corner="smooth">${button}</div>`).clip).toBe('none')
    expect(at('data-corner="smooth"', `<div data-corner="round"><div data-corner="smooth">${button}</div></div>`).clip).toBe('none')
    expect(at('data-profile="quiet" data-corner="soft"', button).clip).toMatch(/^polygon/)
    expect(at('data-profile="quiet"', `<div data-corner="square">${button}</div>`).clip).toMatch(/^polygon/)
    expect(at('data-corner="smooth"', button.replace('id=', 'data-corner="stitch" id=')).clip).toMatch(/^polygon/)
    expect(at('', button.replace('id=', 'data-corner="smooth" id=')).clip).toBe('none')
  })
  it('keeps the edge of an invalid field in the danger colour inside the ring', () => {
    for (const shape of Object.keys(SHAPES)) {
      const doc = page('<input id="it" data-slot="input" data-invalid data-pin="focus-visible">', 'data-corner="smooth"')
      const look = lookOf(shape)
      expect(look.colour(doc.getElementById('it'), 'border-color')).toBe(look.colour(doc.getElementById('it'), '--bark-danger-text'))
    }
  })
})

describe('the paper', () => {
  const ground = (html, body = '') => lookOf('folder').colour(body ? page(body, html).getElementById('it') : page('', html).body, '--ui-background')
  const PAPER = 'hsl(30 40% 99%)'
  it('is warm in light, and the neutral skin as it is in dark', () => {
    expect(ground('data-profile="quiet" data-color-scheme="light"')).toBe(PAPER)
    expect(ground('data-profile="quiet" data-color-scheme="dark"')).toBe(ground('data-color-scheme="dark"'))
    expect(ground('data-paper="warm" data-color-scheme="light"')).toBe(PAPER)
  })
  it("can be turned off, and never lies over another skin's ground or a surface of its own", () => {
    expect(ground('data-profile="quiet" data-paper="plain" data-color-scheme="light"')).toBe('hsl(0 0% 100%)')
    for (const skin of SKINS.filter((s) => s !== 'neutral')) expect(ground(`data-profile="quiet" data-skin="${skin}" data-color-scheme="light"`), skin).toBe(ground(`data-skin="${skin}" data-color-scheme="light"`))
    const raised = '<div id="it" data-surface="raised"></div>'
    expect(ground('data-profile="quiet" data-color-scheme="light"', raised)).toBe(ground('data-color-scheme="light"', raised))
    expect(ground('data-profile="quiet" data-color-scheme="light"', '<div id="it" data-surface="base"></div>')).toBe(PAPER)
  })
})

describe('for everybody', () => {
  it('forced colours show what is chosen by a thicker edge or a fill, never by a shade', () => {
    const screen = { 'forced-colors': 'active' }
    for (const shape of Object.keys(SHAPES)) {
      const { look, doc } = read(shape, 'light', '<span id="it" data-slot="segmented-control"><span data-slot="segmented-control-item" data-unchecked>Web</span><span data-slot="segmented-control-indicator"></span></span>', { screen })
      expect(look.value(doc.querySelector('[data-slot="segmented-control-item"]'), 'border-color')).toBe('Canvas')
      expect(look.value(doc.querySelector('[data-slot="segmented-control-indicator"]'), 'border')).toBe('2px solid Highlight')
      // The words lie over the frame, so the chosen one's own edge must not hide it.
      expect(read(shape, 'light', '<span data-slot="segmented-control"><span id="it" data-slot="segmented-control-item" data-checked>Web</span></span>', { screen }).edge).toBe('Highlight')
      for (const [name, html] of Object.entries(ONS)) for (const pin of Object.values(PIN)) {
        const on = read(shape, 'light', html(pin), { screen })
        expect([on.fill, on.ink, on.edge], `${shape}, ${name}, ${pin}`).toEqual(['Highlight', 'HighlightText', 'Highlight'])
        const off = read(shape, 'light', WORDS[`${name}, off`](pin), { screen })
        expect(off.fill, `${shape}, ${name}, ${pin}`).not.toBe('Highlight')
        if (pin === PIN.focus) for (const s of [on, off]) expect(s.get('outline')).toBe('2px solid Highlight')
      }
      for (const [name, html] of Object.entries(WORDS)) expect(read(shape, 'light', html('data-disabled'), { screen }).ink, `${shape}, ${name}`).toBe('GrayText')
      for (const [name, html] of Object.entries(ONS)) expect(read(shape, 'light', html('data-disabled'), { screen }).fill, `${shape}, ${name}`).toBe('GrayText')
    }
  })
  it('less motion: no name keeps a time, on the page or in a profile', () => {
    const look = lookOf('folder', { 'prefers-reduced-motion': 'reduce' })
    const doc = page('<div data-profile="quiet"></div>', '')
    for (const el of [doc.documentElement, doc.querySelector('div')]) for (const name of Object.keys(MOTION_NAMES)) expect(look.value(el, name), name).toBe('0ms')
  })
  it('names no side by left or right, and sizes nothing but hairlines in pixels, so it turns and grows with the reader', () => {
    const rules = added.replace(/\/\*[^]*?\*\//g, '')
    expect(rules).not.toMatch(/\b(left|right)\b/)
    for (const [, value] of rules.matchAll(/(\d*\.?\d+)px/g)) expect(Number(value)).toBeLessThanOrEqual(4)
    expect(rules).not.toMatch(/!important|\b(font-size|height|width): \d+px/)
  })
})
