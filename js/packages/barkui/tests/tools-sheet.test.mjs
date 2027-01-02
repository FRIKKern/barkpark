// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// barkui-tools.css (build/tools-sheet.mjs): BarkUI for tools that stand on top of another page. Three promises: the page
// is untouched, the page's own plain rules don't reach the tools, and inside [data-barkui] every part is what the
// folder draws. The first two are read rule by rule, the third value by value (dist-cascade.mjs).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import postcss from 'postcss'
import { beforeAll, describe as group, expect, it as test } from 'vitest'
import { paintedContrast } from '../../../../design/derive.mjs'
import { LAYERS, toolsFile } from '../build/dist.mjs'
import { inPartsLayer } from '../build/css-lint.mjs'
import { discoverParts } from '../build/parts.mjs'
import { SURFACES } from '../build/page.mjs'
import { pinStates, skinNames, tokensPath } from '../build/showroom.mjs'
import { STEP } from '../check/highlight.mjs'
import { PAGE, PRINTED, RANKS, STATES, lift } from '../build/tools-sheet.mjs'
import { readWebCss } from '../sdk/assets.mjs'
import { cascade, readSheet, specificity, splitTop } from './dist-cascade.mjs'
import { selects } from './select.mjs'

const parts = discoverParts()
const css = toolsFile('0.0.0-test', parts)
const SKINS = skinNames(readFileSync(tokensPath, 'utf8'))
const base = readFileSync(join(import.meta.dirname, '..', 'css', 'base.css'), 'utf8')
const folder = [readFileSync(tokensPath, 'utf8'), LAYERS, readWebCss(), base, ...parts.map((p) => inPartsLayer(p.css))].join('\n')
// One window for every page: a window for each takes gigabytes here.
const parser = new (new JSDOM('').window.DOMParser)()
const dom = (body, html = '') => parser.parseFromString(`<!doctype html><html ${html}><body>${body}</body></html>`, 'text/html')
/** Every rule of a sheet as it is written, those of @keyframes left out, and what a rule stands in. */
const above = (node, is) => { for (let n = node.parent; n; n = n.parent) if (is(n)) return n; return null }
const ruleNodes = (text) => { const all = []; postcss.parse(text).walkRules((r) => { if (!above(r, (n) => /keyframes$/.test(n.name ?? ''))) all.push(r) }); return all }
/** A selector without what stands in brackets, so only its own combinators are left. */
const bare = (s) => { let t = s.replace(/"[^"]*"/g, ''); while (/[([][^()[\]]*[)\]]/.test(t)) t = t.replace(/[([][^()[\]]*[)\]]/g, ''); return t }
const box = (body, more = '') => `<div data-barkui ${more}>${body}</div>`

// Somebody else's page, with everything a sheet of ours might take for its own.
const PAGE_HTML = `<main id="page" data-theme="dark" data-skin="fjord" data-surface="raised" data-depth="2" data-corner="round" data-profile="quiet" data-paper="warm" data-color-scheme="dark" data-weight="strong">
  <h1>Title</h1><p>Text <a href="#">link</a> <b>b</b> <strong>s</strong> <small>x</small> <code>c</code> <kbd>k</kbd></p><hr><ul><li>one</li></ul>
  <figure><img alt=""></figure><blockquote>q</blockquote><pre>p</pre><table><tr><td>1</td></tr></table><details><summary>s</summary></details>
  <label>l</label><input><select><option>o</option></select><textarea></textarea><button disabled aria-pressed="true">b</button>
  ${parts.map((p) => p.example).join('')}</main>`

// The walk over part counts (tests/counts.mjs) runs every test file forty times on copies of the button. The looks are
// the shipped parts' and the same each time, so there only what grows with the parts is read.
const [describe, it] = process.env.BARKUI_IN_WALK ? [() => {}, () => {}] : [group, test]
test('every part is in the sheet, and nothing in it names the page', () => {
  expect(css).not.toMatch(/:root|:host|\bhtml\b|\bbody\b/)
  for (const part of parts) for (const [, slot] of part.css.matchAll(/^\[data-slot="([\w-]+)"\] \{/gm)) expect(css, part.name).toContain(`[data-slot="${slot}"]:where([data-barkui], [data-barkui] *)`)
})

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
    // An element is written out only when a rule reaches it.
    const reached = outside.flatMap((el) => look.matching(el).map((m) => `${el.outerHTML.slice(0, 80)}: ${m.rule.selector}`))
    expect(reached).toEqual([])
    expect(look.matching(doc.querySelector('[data-barkui] button')).length).toBeGreaterThan(5)
    // 6.8 s on GitHub's machine before the matcher walked the sibling links (0.4 s here); the limit is three times that.
  }, 20000)
  it('gets no layer, no face and no rule that names the page; its pseudo-elements are held as their element is', () => {
    expect(sheet.layers).toEqual([])
    expect(sheet.faces).toEqual([])
    for (const { selector, scope } of sheet.rules) for (const arm of splitTop(selector)) expect(scope || arm.includes('[data-barkui]'), arm).toBeTruthy()
  })
  it('says nothing about the tools that a part does not answer', () => {
    // What pages commonly write on the elements themselves.
    const loud = `* { letter-spacing: 2px; text-transform: uppercase } button, .btn, input, a { margin: 9px; padding: 40px; border: 5px solid red; background: red; box-shadow: 0 0 9px red;
      color: red; font: italic 700 30px fantasy; width: 100%; height: 300px; text-align: right; white-space: pre; min-width: 300px; min-height: 90px; max-width: 5px; float: right; opacity: 0.1; filter: blur(2px); transform: scale(2); transition: all 1s; text-decoration: underline; text-shadow: 1px 1px red; word-spacing: 9px; text-indent: 9px; appearance: auto }`
    const both = cascade(readSheet(`${css}\n${loud}`))
    const slots = ['button', 'toggle', 'menu-trigger', 'popover-close', 'menu-item', 'segmented-control-item', 'input']
    for (const slot of slots) {
      const tag = slot === 'input' ? 'input' : 'button'
      const el = dom(box(`<${tag} class="btn" data-slot="${slot}"></${tag}>`)).querySelector('[data-slot]')
      const props = readSheet(loud).rules.flatMap((r) => r.decls.map((d) => d.prop))
      expect(props.length).toBeGreaterThan(18)
      for (const prop of props) {
        // How a field breaks its lines is the browser's and the writer's: the sheet leaves it alone.
        if (slot === 'input' && prop === 'white-space') continue
        expect(both.value(el, prop), `${prop} on ${slot}`).toBe(look.value(el, prop))
      }
      // A wrapper of the tools' own, between the root and the part, is reached by * and hands nothing on.
      const deep = dom(box(`<div><${tag} data-slot="${slot}"></${tag}></div>`)).querySelector('[data-slot]')
      expect([both.value(deep, 'letter-spacing'), both.value(deep, 'text-transform')]).toEqual(['normal', 'none'])
    }
  })
  it("loses to the tools, whatever plain rules it has: every rule here outweighs any with no id", () => {
    for (const { selector } of sheet.rules) for (const arm of splitTop(selector)) expect(specificity(arm)[0], arm).toBeGreaterThan(0)
  })
})

const SCREENS = [{}, { 'forced-colors': 'active' }, { 'prefers-reduced-motion': 'reduce' }]
const LOOKS = ['', 'data-skin="fjord" data-color-scheme="dark"', 'data-profile="quiet"', 'data-corner="smooth"', 'data-surface="inverse" data-corner="square"']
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
            const props = new Set([...want.properties(el), ...got.properties(b[i])])
            for (const prop of props) {
              read++
              const [w, g] = [want.value(el, prop), got.value(b[i], prop)]
              if (w !== g) expect(g, `${part.name} ${html} ${JSON.stringify(screen)}: ${prop} on ${el.outerHTML.slice(0, 120)}`).toBe(w)
            }
          })
        }
    }
    expect(read).toBeGreaterThan(100000)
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
  // The box and the mark resolved separately, with the colours they inherit from the checkbox.
  const drawn = (source) => {
    const pinned = readSheet(pinStates(source))
    for (const rule of [...pinned.rules]) for (const side of ['before', 'after']) {
      const end = `::${side}`
      const selector = splitTop(rule.selector).filter((s) => s.endsWith(end)).map((s) => s.slice(0, -end.length)).join(', ')
      if (selector) pinned.rules.push({ ...rule, selector, decls: rule.decls.map((d) => ({ ...d, prop: `${side}-${d.prop}` })) })
    }
    return cascade(pinned)
  }
  for (const [name, source] of Object.entries({ folder, tools: css })) it(name + ': a tick and a dash stand in the middle of their box in both text directions', () => {
    const { value } = drawn(source)
    const length = (v) => Function(`return ${v.replace(/calc/g, '').replace(/([\d.]+)rem/g, '($1 * 16)').replace(/px/g, '')}`)()
    const off = []
    for (const mark of ['data-checked', 'data-indeterminate', 'aria-invalid="true" aria-checked="mixed"']) for (const dir of ['ltr', 'rtl']) {
      const el = at(`<ui-checkbox id="it" data-slot="checkbox" role="checkbox" dir="${dir}" ${mark}>Topics</ui-checkbox>`)
      const box = length(value(el, 'before-width')) + 2 * length(splitTop(value(el, 'before-border'), ' ')[0])
      const edges = value(el, 'after-border-width')
      if (!edges) {
        off.push(`${mark}, ${dir}: no mark`)
        continue
      }
      const [, right = '0', , left = right] = splitTop(edges, ' ')
      const width = length(value(el, 'after-width')) + length(left) + length(right)
      // An inset from the start follows the text; translate moves to the right whichever way it runs.
      const [x] = splitTop(value(el, 'after-translate'), ' ')
      const shift = x.endsWith('%') ? (parseFloat(x) / 100) * width : length(x)
      const middle = length(value(el, 'after-inset-inline-start')) + width / 2 + (dir === 'rtl' ? -shift : shift)
      expect(box).toBe(16)
      if (middle !== box / 2) off.push(`${mark}, ${dir}: ${middle}px from the start of a ${box}px box`)
    }
    expect(off, off.join('; ')).toEqual([])
  })
  for (const [name, source] of Object.entries({ folder, tools: css })) it(name + ': a mixed checkbox has the same fill and dash with ARIA alone as with data-indeterminate', () => {
    const { colour } = drawn(source)
    let read = 0
    const states = name === 'folder' ? ['invalid'] : ['', 'disabled', 'invalid']
    for (const state of states) for (const hand of ['', 'hover', 'hover active', 'focus-visible', 'hover focus-visible']) {
      for (const mixed of ['aria-checked="mixed"', 'data-indeterminate']) {
        const more = !state ? '' : mixed === 'data-indeterminate' ? `data-${state}` : `aria-${state}="true"`
        const el = at(`<ui-checkbox id="it" data-slot="checkbox" role="checkbox" tabindex="0" ${mixed} ${more} data-pin="${hand}">Topics</ui-checkbox>`)
        const fill = state === 'invalid' ? '--bark-danger-text' : state ? '--ui-primary'
          : hand.includes('active') ? '--ui-primary-pressed' : hand.includes('hover') ? '--ui-primary-hover' : '--ui-primary'
        const mark = state === 'invalid' ? '--ui-background' : '--ui-primary-foreground'
        const props = ['before-background', 'after-content', 'after-width', 'after-height', 'after-border-width', 'after-border-color', 'after-rotate']
        expect(colour(el, fill)).toBeTruthy()
        expect(colour(el, mark)).toBeTruthy()
        expect(props.map((p) => colour(el, p)), el.outerHTML).toEqual([colour(el, fill), '""', '0.5rem', '0', '2px 0 0', colour(el, mark), undefined])
        expect(colour(el, 'before-border')).toBe(`1px solid ${colour(el, fill)}`)
        if (hand.includes('focus-visible')) expect(colour(el, 'box-shadow')).toContain(colour(el, '--ui-ring-border'))
        if (state === 'disabled') expect(colour(el, 'opacity')).toBe('0.5')
        read++
      }
    }
    expect(read).toBe(name === 'folder' ? 10 : 30)
  })
  const row = (more) => `<div data-slot="menu-content" data-open><button id="it" data-slot="menu-item" ${more}>Heading</button></div>`
  it('a menu row is lit under the pointer and by the keys, a step a person sees off its list, in every skin and scheme', () => {
    const pinned = cascade(readSheet(pinStates(css)))
    for (const skin of SKINS) for (const surface of SURFACES) for (const scheme of ['light', 'dark']) for (const lit of ['data-highlighted', 'data-pin="hover"', 'data-pin="focus-visible"']) {
      const el = dom(box(row(lit), `data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`)).getElementById('it')
      expect(paintedContrast(pinned.colour(el, 'background'), look.colour(el, '--ui-background')), `${skin} ${surface} ${scheme} ${lit}`).toBeGreaterThanOrEqual(STEP - 0.005)
    }
  })
  it('the chosen row has a tick, 3:1 off its list and off the fill of the hand, that stays under the hand and in forced colours', () => {
    /** The declarations of the row's ::before, which the cascade itself passes over. */
    const tick = (html, more, screen = {}) => {
      const el = dom(box(html, more)).getElementById('it')
      const own = readSheet(pinStates(css), screen).rules.filter((r) => splitTop(r.selector).some((s) => /::before$/.test(s) && selects(el, s.replace(/::before$/, ''))))
      return { el, decls: Object.fromEntries(own.flatMap((r) => r.decls).map((d) => [d.prop, d.value])) }
    }
    for (const chosen of ['aria-checked="true"', 'aria-current="true"']) for (const hand of ['', 'data-pin="hover"', 'data-pin="hover active"', 'data-pin="focus-visible"', 'data-highlighted', 'disabled']) for (const screen of [{}, { 'forced-colors': 'active' }]) {
      const { decls } = tick(row(`${chosen} ${hand}`), '', screen)
      expect(decls, `${chosen} ${hand}`).toMatchObject({ content: '""', background: 'currentColor', mask: 'var(--ui-icon-check) center / contain no-repeat', width: '1rem', height: '1rem' })
      expect(decls['forced-color-adjust'], `${chosen} ${hand}`).toBe(screen['forced-colors'] ? 'none' : undefined)
    }
    expect(tick(row(''), '').decls.content).toBeUndefined()
    expect(tick(row('aria-checked="false"'), '').decls.content).toBeUndefined()
    expect(look.value(at(row('')), '--ui-icon-check')).toMatch(/^url\("data:image\/svg/)
    // At rest the chosen row has no fill of its own: nothing that could be too weak to see.
    expect(look.colour(at(row('aria-checked="true"')), 'background')).toBe('transparent')
    let read = 0
    const pinned = cascade(readSheet(pinStates(css)))
    for (const skin of SKINS) for (const surface of SURFACES) for (const scheme of ['light', 'dark']) for (const profile of ['', 'data-profile="quiet"']) for (const hand of ['', 'data-pin="hover"']) {
      const el = dom(box(row(`aria-checked="true" ${hand}`), `${profile} data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`)).getElementById('it')
      // The row on a native button takes its ink from the list (color: inherit).
      const ink = look.colour(el, '--ui-foreground')
      expect(['inherit', ink]).toContain(pinned.colour(el, 'color'))
      const under = hand ? pinned.colour(el, 'background') : look.colour(el, '--ui-background')
      expect(paintedContrast(ink, under), `${skin} ${surface} ${scheme} ${profile} ${hand}`).toBeGreaterThanOrEqual(3)
      read++
    }
    expect(read).toBe(SKINS.length * SURFACES.length * 2 * 2 * 2)
  })
  it('any part may itself be the root: it looks as it does inside one', () => {
    const seen = new Set()
    // `font: inherit` says five things; written out, so the last word on each is found.
    const spelled = readSheet(css)
    for (const r of spelled.rules) r.decls = r.decls.flatMap((d) => (d.prop === 'font' && /inherit/.test(d.value) ? ['font-family', 'font-style', 'font-size', 'font-weight', 'line-height'].map((prop) => ({ ...d, prop })) : [d]))
    const bare = cascade(spelled)
    for (const part of parts) for (const el of dom(part.example).querySelectorAll('[data-slot]')) {
      const shape = `${el.localName} ${[...el.attributes].filter((a) => /^(data-(?!pin|part)|aria-(disabled|pressed|checked|selected|expanded|invalid)|disabled)/.test(a.name)).map((a) => `${a.name}=${a.value}`).join(' ')}`
      if (seen.has(shape)) continue
      seen.add(shape)
      for (const more of ['', 'data-profile="quiet" data-color-scheme="dark"']) {
        const inner = el.cloneNode(false)
        inner.removeAttribute('id')
        const inside = dom(box(inner.outerHTML, more)).querySelector('[data-barkui] > *')
        const root = dom(inner.outerHTML.replace(/^<[\w-]+/, (tag) => `${tag} data-barkui ${more}`)).querySelector('[data-barkui]')
        for (const prop of bare.properties(inside)) {
          if (prop.startsWith('--ui-') || prop.startsWith('--bark-base')) continue
          const part = (v) => {
            const m = /^400 1rem\/1\.5 (.+)$/.exec(v ?? '')
            return m && prop !== '--bark-root-font' ? { 'font-weight': '400', 'font-size': '1rem', 'line-height': '1.5', 'font-style': 'normal', 'font-family': m[1] }[prop] : v
          }
          if (prop === '--bark-root-font') continue
          const [a, b] = [part(bare.colour(inside, prop)), part(bare.colour(root, prop))]
          // Alone, an element inherits from its root what the root says; as the root it says so itself.
          if (a === 'inherit') {
            // What a piece takes from the part it belongs to (a slider's track its corner) is nothing without the part.
            const from = part(bare.colour(inside.parentElement, prop))
            if (from !== undefined) expect(b, `${prop} on ${shape} ${more}`).toBe(from)
          } else expect(b, `${prop} on ${shape} ${more}`).toBe(a)
        }
      }
    }
    expect(seen.size).toBeGreaterThan(80)
    for (const slot of ['button', 'toggle', 'input', 'menu-trigger', 'tooltip-content']) expect(bare.value(dom(`<button data-barkui data-slot="${slot}"></button>`).querySelector('button'), 'font-family'), slot).toMatch(/system-ui/)
    // and what stands under a root still takes the root's letters
    expect(bare.value(dom(box('<button data-slot="button"></button>')).querySelector('button'), 'font-family')).toBe('inherit')
  }, 60000)
  it('a lone part has the corner its root asks for: smooth and uncut, or knit', () => {
    for (const slot of ['button', 'toggle', 'input', 'menu-item']) {
      const get = (more) => { const el = dom(`<button data-barkui ${more} data-slot="${slot}">P</button>`).querySelector('button'); return ['border-radius', 'clip-path', 'background-image'].map((p) => look.value(el, p)) }
      for (const more of ['data-profile="quiet"', 'data-corner="smooth"']) expect(get(more), `${slot} ${more}`).toEqual(['0.375rem', 'none', 'none'])
      expect(get('data-profile="quiet" data-corner="soft"')[1], slot).toMatch(/^polygon/)
    }
  })
  it('a label, a hint and an error with no field round them have the size a field gives, never the page\'s', () => {
    for (const slot of ['field-label', 'field-description', 'field-error']) for (const html of [`<p data-barkui data-slot="${slot}"></p>`, box(`<p data-slot="${slot}"></p>`), box(`<div data-slot="field"><p data-slot="${slot}"></p></div>`)])
      expect(look.value(dom(html).querySelector('p'), 'font-size'), html).toBe('0.8125rem')
  })
  it('the words of every part that is a root can be read on its own fill', () => {
    for (const html of ['<button data-slot="button" data-variant="solid">P</button>', '<button data-slot="button" data-variant="destructive">P</button>', '<button data-slot="button">P</button>', '<button data-slot="toggle" aria-pressed="true">P</button>', '<div data-slot="tooltip-content">P</div>', '<div data-slot="popover-content">P</div>', '<button data-slot="menu-trigger" aria-expanded="true">P</button>'])
      for (const skin of SKINS) for (const scheme of ['light', 'dark']) for (const profile of ['', 'data-profile="quiet"']) {
        const el = dom(html.replace(' data-slot', ` data-barkui ${profile} data-skin="${skin}" data-color-scheme="${scheme}" data-slot`)).querySelector('[data-barkui]')
        const fill = look.colour(el, 'background')
        expect(paintedContrast(look.colour(el, 'color'), fill === 'transparent' ? look.colour(el, '--ui-background') : fill), el.outerHTML).toBeGreaterThanOrEqual(4.5)
      }
  })
  it('a part that names a surface can be read whatever page it stands on: it paints a ground, at rest, under the hand, pressed and off', () => {
    // The ground is the one painted: a background says two things, and transparent is the page's, which may be white or black.
    const painted = readSheet(pinStates(css))
    for (const r of painted.rules) r.decls = r.decls.flatMap((d) => (d.prop === 'background' ? [d, { ...d, prop: 'background-color' }] : [d]))
    const real = cascade(painted)
    const clear = (c) => c === undefined || c === 'transparent'
    const shapes = new Map()
    for (const part of parts) for (const el of dom(part.example).querySelectorAll('[data-slot]')) {
      const bare = el.cloneNode(false)
      for (const { name } of [...bare.attributes]) if (!/^(type|data-(?!pin|part)|aria-(disabled|pressed|checked|selected|expanded|invalid)$|disabled$)/.test(name)) bare.removeAttribute(name)
      const words = /^(input|textarea|select)$/.test(el.localName) || [...el.childNodes].some((n) => (n.nodeType === 3 && n.data.trim()) || n.localName === 'svg')
      shapes.set(bare.outerHTML, shapes.get(bare.outerHTML) || words)
    }
    for (const html of ['<button data-slot="button" data-variant="ghost"></button>', '<button data-slot="menu-trigger" data-variant="ghost"></button>', '<button data-slot="popover-trigger"></button>']) shapes.set(html, true)
    const HANDS = ['', 'data-pin="hover"', 'data-pin="hover active"', 'disabled']
    const wrong = [], pieces = new Set()
    let read = 0
    // One page for them all, and one part on it at a time: a page for each would take the machine's memory.
    const page = dom('')
    for (const [html, words] of shapes) for (const look of ['', 'data-profile="quiet"']) for (const surface of SURFACES) for (const scheme of ['light', 'dark']) for (const hand of HANDS) {
      page.body.innerHTML = html.replace(/^<[\w-]+/, (tag) => `${tag} data-barkui ${look} data-surface="${surface}" data-color-scheme="${scheme}" ${hand}`)
      const el = page.body.firstElementChild
      const ground = real.colour(el, 'background-color')
      read++
      // A piece with nothing to read, whose fill is named by the part it belongs to and by nothing here.
      if (ground === undefined && !words) { pieces.add(el.dataset.slot); continue }
      if (clear(ground)) wrong.push(`${el.outerHTML}: no ground of its own`)
      // What is off is muted on purpose; its ground is asked for, not its strength.
      if (!words || (hand === 'disabled')) continue
      const ink = real.colour(el, 'color')
      const contrast = Math.min(...(clear(ground) ? ['hsl(0 0% 100%)', 'hsl(0 0% 0%)'] : [ground]).map((g) => paintedContrast(ink, g)))
      if (contrast < 4.5) wrong.push(`${el.outerHTML}: ${contrast.toFixed(2)} (${ink} on ${ground})`)
    }
    expect([...pieces]).toEqual(['slider-indicator', 'slider-thumb'])
    expect(wrong.slice(0, 20)).toEqual([])
    expect(read).toBe(shapes.size * 2 * SURFACES.length * 2 * HANDS.length)
    expect(shapes.size).toBeGreaterThan(80)
  }, 120000)
  it('a text of several lines keeps its lines, in a root and as one', () => {
    for (const html of [box('<textarea data-slot="textarea"></textarea>'), '<textarea data-barkui data-slot="textarea"></textarea>'])
      expect(look.value(dom(html).querySelector('textarea'), 'white-space')).toBeUndefined()
  })
  it('a root with a surface paints it, and a part on a surface of its own keeps its fill', () => {
    const paint = (html) => { const el = dom(html).querySelector('[data-barkui]'); return [look.value(el, 'background') ?? look.colour(el, 'background-color'), look.colour(el, '--ui-background')] }
    for (const s of SURFACES) expect(paint(`<div data-barkui data-surface="${s}"></div>`)[0], s).toBe(paint(`<div data-barkui data-surface="${s}"></div>`)[1])
    const el = dom('<button data-barkui data-surface="inverse" data-slot="button" data-variant="solid">P</button>').querySelector('button')
    expect(look.colour(el, 'color')).toBe(look.colour(el, '--ui-primary-foreground'))
  })
  it('a sliding switch moves its knob with its track', () => {
    const knob = (more) => look.value(dom(box(`<button data-slot="switch" ${more}><span id="it" data-slot="switch-thumb"></span></button>`)).getElementById('it'), 'margin-inline-start')
    for (const on of ['data-checked', 'aria-checked="true"']) expect(knob(on), on).toBe('auto')
    expect(knob('aria-checked="false"')).toBeUndefined()
  })
  it('forced colours show what is on, where the hand is and what is off, with no profile too', () => {
    const forced = cascade(readSheet(pinStates(css), { 'forced-colors': 'active' }))
    for (const profile of ['', 'data-profile="quiet"']) {
      const get = (html, prop) => forced.value(dom(box(html, profile)).getElementById('it'), prop)
      for (const off of ['disabled', 'aria-disabled="true"', 'data-disabled']) for (const slot of ['button', 'menu-trigger', 'toggle', 'menu-item']) expect(get(`<button id="it" data-slot="${slot}" ${off}>P</button>`, 'color'), `${profile} ${slot} ${off}`).toBe('GrayText')
      expect(get('<button id="it" data-slot="toggle" aria-pressed="true">P</button>', 'background')).toBe('Highlight')
      expect(get('<button id="it" data-slot="toggle" aria-pressed="true" disabled>P</button>', 'background')).toBe('GrayText')
      expect(get(row('data-pin="hover"'), 'background')).toBe('Highlight')
      expect(get(row('disabled data-pin="hover"'), 'background')).not.toBe('Highlight')
      expect(get(row('disabled'), 'opacity')).toBe('1')
      // A sliding switch: the track is filled when it is on, and its knob is another of the system's colours than the track.
      const slide = (more) => { const html = `<button id="it" data-slot="switch" ${more}><span data-slot="switch-thumb"></span></button>`; return ['background', 'forced-color-adjust', '--bark-switch-thumb'].map((p) => get(html, p)) }
      for (const hand of ['', 'data-pin="hover"', 'data-pin="hover active"']) expect(slide(`aria-checked="true" ${hand}`), hand).toEqual(['Highlight', 'none', 'HighlightText'])
      expect(slide('aria-checked="false"').slice(1)).toEqual([undefined, 'ButtonText'])
      expect(slide('aria-checked="true" disabled')).toEqual(['GrayText', 'none', 'Canvas'])
      expect(slide('aria-checked="false" disabled')[2]).toBe('GrayText')
    }
    const knob = readSheet(css, { 'forced-colors': 'active' }).rules.filter((r) => r.selector.includes('switch-thumb') && r.selector.endsWith('::before')).flatMap((r) => r.decls)
    expect(Object.fromEntries(knob.map((d) => [d.prop, d.value]))).toMatchObject({ background: 'var(--bark-switch-thumb)', 'forced-color-adjust': 'none' })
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

// What a tool may ask for beyond the folder's own looks (css/tools.css), and the place where the sheet stops.
describe('what a tool may ask for', () => {
  const PLACES = SKINS.flatMap((skin) => SURFACES.flatMap((surface) => ['light', 'dark'].flatMap((scheme) => ['', 'data-profile="quiet"'].map((profile) => `${profile} data-skin="${skin}" data-surface="${surface}" data-color-scheme="${scheme}"`))))
  const button = (more, where = '', tag = 'button') => dom(box(`<${tag} data-slot="button" ${more}>Leave it</${tag}>`, where)).querySelector('[data-slot]')

  it('a button has no line under its words, and nothing else the page says of links, whatever element it is', () => {
    const loud = 'a, a:hover, span, div { text-decoration: underline; padding: 40px; margin: 9px; width: 100%; height: 300px; min-width: 300px; min-height: 90px; float: right; text-align: right; box-shadow: 0 0 9px red; opacity: 0.1; filter: blur(2px); transform: scale(2); transition: all 1s; background: red; color: red; font: italic 700 30px fantasy }'
    const both = cascade(readSheet(`${css}\n${loud}`))
    const props = readSheet(loud).rules[0].decls.map((d) => d.prop)
    expect(props.length).toBeGreaterThan(15)
    for (const more of ['', 'data-variant="outline"', 'data-variant="solid"', 'aria-disabled="true"']) for (const tag of ['a', 'span', 'div', 'button']) {
      const alone = dom(`<${tag} data-barkui data-slot="button" ${more}>Open it</${tag}>`).querySelector('[data-slot]')
      for (const el of [button(more, '', tag), alone]) expect(both.value(el, 'text-decoration'), el.outerHTML).toBe('none')
      for (const prop of props) expect(both.value(button(more, '', tag), prop), `${prop} on ${tag} ${more}`).toBe(look.value(button(more), prop))
    }
  })

  const edge = (sheetLook, el) => sheetLook.colour(el, 'border-color') ?? /^1px solid (.+)$/.exec(sheetLook.colour(el, 'border'))?.[1]
  it('data-variant="outline" is a quiet button with an edge: 3:1 off its ground in every look, under the hand, pressed and off, and nothing else is painted', () => {
    const pinned = cascade(readSheet(pinStates(css)))
    for (const where of PLACES) for (const hand of ['', 'data-pin="hover"', 'data-pin="hover active"', 'disabled']) {
      const el = button(`data-variant="outline" ${hand}`, where)
      const ground = look.colour(el, '--ui-background')
      const line = edge(pinned, el)
      expect(line, `${where} ${hand}`).not.toBe('transparent')
      expect(paintedContrast(line, ground), `${where} ${hand}`).toBeGreaterThanOrEqual(3)
      // The stitches of the knit corner are drawn in the same ink.
      expect(pinned.colour(el, '--bark-corner-edge'), `${where} ${hand}`).toBe(line)
      const fill = pinned.colour(el, 'background-color') ?? pinned.colour(el, 'background')
      if (!hand || hand === 'disabled') expect(fill, `${where} ${hand}`).toBe('transparent')
      if (hand !== 'disabled') expect(paintedContrast(pinned.colour(el, 'color'), fill === 'transparent' ? ground : fill), `${where} ${hand}`).toBeGreaterThanOrEqual(4.5)
    }
    // Not the frame that says "this is on".
    const quiet = 'data-profile="quiet"'
    expect(edge(pinned, button('data-variant="outline"', quiet))).not.toBe(look.colour(button('', quiet), '--ui-muted-foreground'))
  })

  const px = (v) => {
    const m = /^calc\(([\d.]+)rem \* ([\d.]+)\)$/.exec(v)
    return m ? m[1] * m[2] * 16 : v
  }
  it('data-size="touch" is 44px high with 10px at each side, and the other sizes are what they were', () => {
    const size = (more, where) => { const el = button(more, where); return [...['height', 'min-width', 'padding-inline'].map((p) => px(look.value(el, p))), look.value(el, 'font-size')] }
    for (const where of ['', 'data-profile="quiet"']) for (const variant of ['', 'data-variant="outline"', 'data-variant="solid"', 'data-variant="ghost"']) {
      expect(size(`data-size="touch" ${variant}`, where), `${where} ${variant}`).toEqual([44, 44, 10, '0.875rem'])
      expect(size(`data-size="sm" ${variant}`, where)).toEqual([28, 28, 10, '0.8125rem'])
      expect(size(`data-size="lg" ${variant}`, where)).toEqual([44, 44, 20, '0.9375rem'])
      expect(size(variant, where).slice(0, 2)).toEqual([36, 36])
    }
    expect(px(look.value(button(''), 'padding-inline'))).toBe(14)
    expect(look.value(button('', 'data-profile="quiet"'), 'padding-inline')).toBe('calc(calc(0.25rem * 5) / 2 - 1px)')
  })

  it('both keep the focus ring a plain button has, on a smooth corner and a knit one, also while they wait', () => {
    const pinned = cascade(readSheet(pinStates(css)))
    const RING = ['outline', 'box-shadow', 'border-color', 'background-image', '--bark-ring-edge']
    const ring = (more, where) => { const el = button(`${more} data-pin="focus-visible"`, where); return RING.map((p) => pinned.colour(el, p)) }
    for (const where of ['data-corner="soft"', 'data-corner="soft" data-profile="quiet"']) for (const waits of ['', 'aria-disabled="true"']) for (const more of ['data-variant="outline"', 'data-size="touch"', 'data-variant="outline" data-size="touch"']) {
      expect(ring(`${more} ${waits}`, where), `${where} ${more} ${waits}`).toEqual(ring(waits, where))
      expect(ring(`${more} ${waits}`, where)[2], `${where} ${more} ${waits}`).toBe(look.colour(button(''), '--ui-ring-border'))
    }
    for (const where of ['data-corner="smooth"', 'data-profile="quiet"']) for (const waits of ['', 'aria-disabled="true"']) for (const more of ['data-variant="outline"', 'data-size="touch"']) {
      const [, shadow] = ring(`${more} ${waits}`, where)
      expect(shadow, `${where} ${more} ${waits}`).toBe(ring('', where)[1])
      expect(shadow).toContain(look.colour(button('', where), '--ui-ring-border'))
    }
  })
})

describe('data-barkui="off"', () => {
  const STOP = ':where(:not([data-barkui="off"], [data-barkui="off"] *))'
  it('is written on every rule there is, also a rule inside another that reaches further down', () => {
    const open = []
    let held = 0
    for (const node of ruleNodes(css)) {
      const scope = above(node, (n) => n.name === 'scope')
      if (scope) {
        const [, from, until] = /^\((.*)\) to \((.*)\)$/.exec(scope.params)
        if (splitTop(from).every((s) => s.endsWith(STOP)) && splitTop(until).includes('[data-barkui="off"]')) held++
        else open.push(`@scope ${scope.params}`)
        continue
      }
      for (const arm of splitTop(node.selector)) {
        // A rule in another says & for the element that one is about, which is held there. Anything beyond it is not.
        const same = above(node, (n) => n.type === 'rule') && /^&(?![\w*])/.test(arm) && !/[\s>+~]/.test(bare(arm))
        if (same || arm.replace(/::[\w-]+(\([^)]*\))?$/, '').endsWith(STOP)) held++
        else open.push(arm)
      }
    }
    expect(open).toEqual([])
    expect(held).toBeGreaterThan(900)
  })
  it('gets nothing from the sheet, nor does anything in it, however many parts stand round it; a root that is a part is reached', () => {
    const slots = [...new Set([...css.matchAll(/\[data-slot="([\w-]+)"\]/g)].map(([, s]) => s))]
    const inside = (off) => dom(`<div data-barkui data-profile="quiet">${slots.map((s) => `<div data-slot="${s}">`).join('')}<div ${off} data-slot="popover-content" data-surface="raised" data-skin="fjord" data-profile="quiet" data-corner="smooth">
      <p>Text <a href="#">link</a><small>s</small></p><svg></svg>${parts.map((p) => p.example).join('')}<div data-barkui data-corner="smooth"><button data-barkui data-slot="button">In it again</button></div></div>`)
    const doc = inside('id="off" data-barkui="off"')
    const all = [doc.getElementById('off'), ...doc.querySelectorAll('#off *')]
    expect(all.length).toBeGreaterThan(300)
    expect(all.flatMap((el) => look.matching(el).map((m) => `${el.outerHTML.slice(0, 80)}: ${m.rule.selector}`))).toEqual([])
    // The same page with the word taken away is full of rules: what holds them out is the word.
    const on = inside('id="off"')
    for (const el of [on.getElementById('off'), on.querySelector('#off svg'), on.querySelector('#off [data-slot="button"]')]) expect(look.matching(el).length, el.localName).toBeGreaterThan(0)
    const root = dom('<button data-barkui data-slot="button" data-variant="outline">Undo</button>').querySelector('button')
    expect(look.value(root, 'height')).toBe(look.value(dom(box('<button data-slot="button"></button>')).querySelector('button'), 'height'))
  })
})
