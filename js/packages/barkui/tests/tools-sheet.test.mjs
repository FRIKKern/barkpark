// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// barkui-tools.css (build/tools-sheet.mjs): BarkUI for tools that stand on top of another page. Three promises: the page
// is untouched, the page's own plain rules don't reach the tools, and inside [data-barkui] every part is what the
// folder draws. The first two are read rule by rule, the third value by value (dist-cascade.mjs).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { beforeAll, describe, expect, it } from 'vitest'
import { paintedContrast } from '../../../../design/derive.mjs'
import { LAYERS, toolsFile } from '../build/dist.mjs'
import { inPartsLayer } from '../build/css-lint.mjs'
import { discoverParts } from '../build/parts.mjs'
import { pinStates, tokensPath } from '../build/showroom.mjs'
import { PAGE, PRINTED, RANKS, STATES, lift } from '../build/tools-sheet.mjs'
import { readWebCss } from '../sdk/assets.mjs'
import { cascade, readSheet, specificity, splitTop } from './dist-cascade.mjs'

// Every part here is read in the shipped sheets, also in the walk over part counts (tests/counts.mjs), which copies the
// button alone; there one screen and one look are enough, since the parts are the same in every copy.
const parts = discoverParts(process.env.BARKUI_SOURCE_PARTS)
const WALK = Boolean(process.env.BARKUI_IN_WALK)
const css = toolsFile('0.0.0-test', parts)
const base = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const folder = [readFileSync(tokensPath, 'utf8'), LAYERS, readWebCss(), base, ...parts.map((p) => inPartsLayer(p.css))].join('\n')
const dom = (body, html = '') => new JSDOM(`<!doctype html><html ${html}><body>${body}</body></html>`).window.document
const box = (body, more = '') => `<div data-barkui ${more}>${body}</div>`

// Somebody else's page, with everything a sheet of ours might take for its own.
const PAGE_HTML = `<main id="page" data-theme="dark" data-skin="fjord" data-surface="raised" data-depth="2" data-corner="round" data-profile="quiet" data-paper="warm" data-color-scheme="dark" data-weight="strong">
  <h1>Title</h1><p>Text <a href="#">link</a> <b>b</b> <strong>s</strong> <small>x</small> <code>c</code> <kbd>k</kbd></p><hr><ul><li>one</li></ul>
  <figure><img alt=""></figure><blockquote>q</blockquote><pre>p</pre><table><tr><td>1</td></tr></table><details><summary>s</summary></details>
  <label>l</label><input><select><option>o</option></select><textarea></textarea><button disabled aria-pressed="true">b</button>
  ${parts.map((p) => p.example).join('')}</main>`

let sheet
let look
beforeAll(() => {
  sheet = readSheet(css)
  look = cascade(sheet)
})

describe('the page underneath', () => {
  it('is reached by no rule of the sheet, not even one on its root or with our own attributes', () => {
    const doc = dom(`${PAGE_HTML}${box('<button data-slot="button">Undo</button>')}`, 'data-theme="dark" data-skin="fjord"')
    const outside = [...doc.querySelectorAll('*')].filter((el) => !el.closest('[data-barkui]'))
    expect(outside.length).toBeGreaterThan(300)
    for (const el of outside) expect(look.matching(el).map((m) => m.rule.selector), el.outerHTML.slice(0, 80)).toEqual([])
    expect(look.matching(doc.querySelector('[data-barkui] button')).length).toBeGreaterThan(5)
  })
  it('gets no layer, no face and no rule that names the page; its pseudo-elements are held as their element is', () => {
    expect(sheet.layers).toEqual([])
    expect(sheet.faces).toEqual([])
    expect(css).not.toMatch(/:root|:host|\bhtml\b|\bbody\b/)
    for (const { selector, scope } of sheet.rules) for (const arm of splitTop(selector)) expect(scope || arm.includes('[data-barkui]'), arm).toBeTruthy()
  })
  it('says nothing about the tools that a part does not answer', () => {
    // What pages commonly write on the elements themselves.
    const loud = `* { letter-spacing: 2px; text-transform: uppercase } button, .btn, input, a { margin: 9px; padding: 40px; border: 5px solid red; background: red; box-shadow: 0 0 9px red;
      color: red; font: italic 700 30px fantasy; min-width: 300px; min-height: 90px; max-width: 5px; float: right; opacity: 0.1; filter: blur(2px); transform: scale(2); transition: all 1s; text-decoration: underline; text-shadow: 1px 1px red; word-spacing: 9px; text-indent: 9px; appearance: auto }`
    const both = cascade(readSheet(`${css}\n${loud}`))
    const slots = ['button', 'toggle', 'menu-trigger', 'popover-close', 'menu-item', 'segmented-control-item', 'input']
    for (const slot of slots) {
      const tag = slot === 'input' ? 'input' : 'button'
      const el = dom(box(`<${tag} class="btn" data-slot="${slot}"></${tag}>`)).querySelector('[data-slot]')
      const props = readSheet(loud).rules.flatMap((r) => r.decls.map((d) => d.prop))
      expect(props.length).toBeGreaterThan(18)
      for (const prop of props) expect(both.value(el, prop), `${prop} on ${slot}`).toBe(look.value(el, prop))
      // A wrapper of the tools' own, between the root and the part, is reached by * and hands nothing on.
      const deep = dom(box(`<div><${tag} data-slot="${slot}"></${tag}></div>`)).querySelector('[data-slot]')
      expect([both.value(deep, 'letter-spacing'), both.value(deep, 'text-transform')]).toEqual(['normal', 'none'])
    }
  })
  it("loses to the tools, whatever plain rules it has: every rule here outweighs any with no id", () => {
    for (const { selector } of sheet.rules) for (const arm of splitTop(selector)) expect(specificity(arm)[0], arm).toBeGreaterThan(0)
  })
})

const SCREENS = WALK ? [{}] : [{}, { 'forced-colors': 'active' }, { 'prefers-reduced-motion': 'reduce' }]
const LOOKS = WALK ? [''] : ['', 'data-skin="fjord" data-color-scheme="dark"', 'data-profile="quiet"', 'data-corner="smooth"', 'data-surface="inverse" data-corner="square"']
describe('inside [data-barkui]', () => {
  it('gives every element of every part, in every state its example shows, each value the folder gives it', () => {
    let read = 0
    for (const screen of SCREENS) {
      const plain = readSheet(pinStates(folder), screen)
      plain.rules = plain.rules
        .map((r) => ({ ...r, selector: splitTop(r.selector).filter((s) => !PAGE.includes(s) && !PRINTED.includes(s)).join(', ') }))
        .filter((r) => r.selector)
      const want = cascade(plain)
      const lifted = readSheet(pinStates(css), screen)
      // The added states answer what an example says in ARIA; the comparison is of UI SDK's own attributes, so the
      // examples stand here with both, as UI SDK writes them, and css/tools.css (the lowest and the top rank) is read on
      // its own, above and below.
      const ids = (r) => specificity(splitTop(r.selector)[0])[0]
      lifted.rules = lifted.rules.filter((r) => ids(r) > 1 && ids(r) < RANKS.length)
      const got = cascade(lifted)
      for (const html of LOOKS)
        for (const part of parts) {
          const own = dom(part.example, html)
          const tools = dom(box(part.example, html))
          const [a, b] = [[...own.body.querySelectorAll('*')], [...tools.querySelectorAll('[data-barkui] *')]]
          expect(b.length).toBe(a.length)
          a.forEach((el, i) => {
            // An element whose ARIA says a state its attributes don't is a state of its own (a test below).
            if (Object.entries(STATES).some(([hook, says]) => !el.matches(hook) && says.some((s) => s.startsWith('[') && el.matches(s)))) return
            const props = new Set([...want.matching(el), ...got.matching(b[i])].flatMap((m) => m.rule.decls.map((d) => d.prop)))
            for (const prop of props) {
              read++
              const [w, g] = [want.value(el, prop), got.value(b[i], prop)]
              if (w !== g) expect(g, `${part.name} ${html} ${JSON.stringify(screen)}: ${prop} on ${el.outerHTML.slice(0, 120)}`).toBe(w)
            }
          })
        }
    }
    expect(read).toBeGreaterThan(WALK ? 5000 : 100000)
  }, 120000)
  it('keeps the order of the layers in its strength, and nothing in a layer can pass the next', () => {
    expect(RANKS.map((r) => specificity(`a${lift(r)}`)[0])).toEqual([1, 2, 3, 4, 5, 6, 7, 8])
  })
})

describe('with no script', () => {
  const at = (html) => dom(box(html, 'data-profile="quiet" data-color-scheme="light"')).getElementById('it')
  const pairs = [
    ['<button id="it" data-slot="button" data-variant="solid" data-disabled>Publish</button>', ['<button id="it" data-slot="button" data-variant="solid" disabled>Publish</button>', '<button id="it" data-slot="button" data-variant="solid" aria-disabled="true">Publish</button>']],
    ['<button id="it" data-slot="toggle" data-pressed>Italic</button>', ['<button id="it" data-slot="toggle" aria-pressed="true">Italic</button>']],
    ['<div data-slot="toolbar"><button id="it" data-slot="toggle" data-pressed>Italic</button></div>', ['<div data-slot="toolbar"><button id="it" data-slot="toggle" aria-pressed="true">Italic</button></div>']],
    ['<button id="it" data-slot="menu-trigger" data-open>More</button>', ['<button id="it" data-slot="menu-trigger" aria-expanded="true">More</button>']],
    ['<input id="it" data-slot="input" data-invalid>', ['<input id="it" data-slot="input" aria-invalid="true">']],
    ['<span data-slot="segmented-control"><button id="it" data-slot="segmented-control-item" data-checked>Web</button></span>', ['<span data-slot="segmented-control"><button id="it" data-slot="segmented-control-item" aria-checked="true">Web</button></span>']],
  ]
  it('what the browser and ARIA say looks as what UI SDK writes', () => {
    for (const [hook, plain] of pairs) for (const html of plain) for (const prop of ['background', 'background-color', 'color', 'border-color', '--bark-toggle-edge', 'opacity'])
      expect(look.colour(at(html), prop), `${prop}: ${html}`).toBe(look.colour(at(hook), prop))
    // and that is not the look at rest
    expect(look.colour(at('<button id="it" data-slot="toggle" aria-pressed="true">I</button>'), '--bark-toggle-edge')).not.toBe(look.colour(at('<button id="it" data-slot="toggle" aria-pressed="false">I</button>'), '--bark-toggle-edge'))
  })
  it('a menu row is lit under the pointer and by the keys, and the chosen row has a quieter fill of its own', () => {
    const row = (more) => `<div data-slot="menu-content" data-open><button id="it" data-slot="menu-item" ${more}>Heading</button></div>`
    const pinned = cascade(readSheet(pinStates(css)))
    const fill = (more) => pinned.colour(at(row(more)), 'background')
    const el = at(row(''))
    for (const lit of ['data-highlighted', 'data-pin="hover"', 'data-pin="focus-visible"']) expect(fill(lit), lit).toBe(look.colour(el, '--bark-highlight'))
    expect(fill('')).not.toBe(look.colour(el, '--bark-highlight'))
    for (const chosen of ['aria-checked="true"', 'aria-current="true"']) {
      expect(fill(chosen), chosen).toBe(look.colour(el, '--bark-selected'))
      expect(fill(`${chosen} data-pin="hover"`), chosen).toBe(look.colour(el, '--bark-highlight'))
    }
    expect(paintedContrast(look.colour(el, '--ui-foreground'), look.colour(el, '--bark-selected'))).toBeGreaterThan(4.5)
  })
  it('a button that waits looks off and still takes the press', () => {
    const el = at('<button id="it" data-slot="button" data-variant="solid" aria-disabled="true">Publish</button>')
    expect(look.value(el, 'cursor')).toBe('pointer')
    expect(look.value(el, 'pointer-events') ?? 'auto').toBe('auto')
    expect(look.value(at('<button id="it" data-slot="button" disabled>Publish</button>'), 'cursor')).toBe('not-allowed')
  })
  it('a switch no script places a frame in shows the choice by an edge on the choice', () => {
    const html = (more) => `<div data-slot="segmented-control"><button id="it" data-slot="segmented-control-item" ${more}>Wide</button></div>`
    expect(look.colour(at(html('aria-checked="true"')), 'border-color')).toBe(look.colour(at(html('')), '--ui-muted-foreground'))
    expect(look.value(at(html('aria-checked="false"')), 'border-color')).toBeUndefined()
  })
  it('a box is only a box: ground, edge, corner, shadow, and it is placed by whoever draws it', () => {
    const el = at('<div id="it" data-slot="popover-content">Here</div>')
    for (const prop of ['background', 'border', 'border-radius', 'box-shadow', 'padding']) expect(look.value(el, prop), prop).toBeTruthy()
    for (const prop of ['position', 'inset', 'top', 'left', 'transform']) expect(look.value(el, prop), prop).toBeUndefined()
  })
  it('a field has 16px letters on a phone', () => {
    const phone = cascade(readSheet(css, { pointer: 'coarse' }))
    for (const slot of ['input', 'password-input-control', 'number-input-control', 'combobox-input', 'autocomplete-input'])
      expect(phone.value(at(`<input id="it" data-slot="${slot}">`), 'font-size'), slot).toBe('1rem')
  })
})
