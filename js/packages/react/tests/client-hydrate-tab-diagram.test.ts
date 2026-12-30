// @vitest-environment happy-dom
// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// Diagrams inside tab panels. Mermaid sizes its text by measuring it in the node
// it draws in, and a closed panel measures 0×0. happy-dom has no layout, so
// `measure` supplies that one browser rule. The last test uses the real mermaid.

import { afterEach, beforeEach, expect, it, vi } from 'vitest'

type RunOptions = { nodes: HTMLElement[] }
type Mermaid = { initialize(config: object): void; run(opts: RunOptions): Promise<void> }

const syntaxError = new Error('invalid diagram')
let theme = ''
let drawn: string[] = []
let real: Mermaid | undefined
/** Runs between the first diagram and the next. */
let afterFirst: (() => unknown) | undefined

function measure(el: Element): { width: number; height: number } {
  const hidden = !el.isConnected || el.closest('[hidden]') !== null
  return hidden ? { width: 0, height: 0 } : { width: 72, height: 20 }
}

vi.mock('mermaid', () => ({
  default: {
    initialize(config: { theme: string }) {
      theme = config.theme
      real?.initialize(config)
    },
    // Like mermaid 11: skips processed nodes, empties the node, measures in it
    // later, draws past a broken diagram and throws its error at the end.
    async run(opts: RunOptions) {
      if (real) return real.run(opts)
      let failed: Error | undefined
      for (const node of opts.nodes) {
        if (node.getAttribute('data-processed')) continue
        node.setAttribute('data-processed', 'true')
        const source = node.textContent ?? ''
        node.textContent = ''
        await new Promise((resolve) => setTimeout(resolve, 5))
        if (source === 'broken') {
          failed ??= syntaxError
          continue
        }
        const { width, height } = measure(node)
        drawn.push(source)
        node.innerHTML = `<svg data-size="${width}x${height}" data-theme="${theme}">${source}</svg>`
        if (drawn.length === 1) await afterFirst?.()
      }
      if (failed) throw failed
    },
  },
}))

const { hydratePortableDoc, stopMermaidThemeWatch } = await import('../src/client')

beforeEach(() => {
  document.documentElement.dataset.theme = 'light'
  drawn = []
})

afterEach(() => {
  stopMermaidThemeWatch(document)
  vi.restoreAllMocks()
  real = undefined
  afterFirst = undefined
  document.body.innerHTML = ''
})

const pre = (source: string) => `<pre class="mermaid">${source}</pre>`
const strip = (kind: 'tabs' | 'code-tabs', ...panels: string[]) => `<div class="bp-${kind}">
  ${panels.map((_, i) => `<button class="bp-${kind}__tab" data-lang="${i}">${i}</button>`).join('')}
  ${panels.map((p, i) => `<div class="bp-${kind}__panel" data-lang="${i}">${p}</div>`).join('')}</div>`

const click = (i: number) => document.querySelectorAll<HTMLElement>('button')[i]!.click()
/** What the reader's own `<pre>` nodes hold: `size theme source`, per diagram. */
const shown = () => Array.from(document.querySelectorAll('pre.mermaid'), (p) => {
  const svg = p.querySelector('svg')
  return svg && `${svg.getAttribute('data-size')} ${svg.getAttribute('data-theme')} ${svg.textContent}`
})

it.each(['tabs', 'code-tabs'] as const)('draws a diagram in a closed %s panel at full size', async (kind) => {
  document.body.innerHTML = strip(kind, 'A', pre('one'))
  expect(await hydratePortableDoc(document)).toMatchObject({ mermaid: 1 })
  expect(shown()).toEqual(['72x20 default one'])
  // Nothing extra is left in the strip.
  expect(document.querySelector(`.bp-${kind}`)!.querySelectorAll(':scope > div')).toHaveLength(2)
})

it('draws a diagram in nested tabs once, however often it is opened or hydrated', async () => {
  document.body.innerHTML = strip('tabs', 'A', strip('tabs', 'B', pre('one')))
  await Promise.all([hydratePortableDoc(document), hydratePortableDoc(document)])
  for (const i of [1, 0, 1]) click(i)
  await hydratePortableDoc(document)
  expect(shown()).toEqual(['72x20 default one'])
  expect(drawn).toEqual(['one'])
})

it('leaves a diagram that is still being drawn alone when hydrated again', async () => {
  document.body.innerHTML = strip('tabs', 'A', pre('one') + pre('two'))
  let second: unknown
  afterFirst = async () => { second = await hydratePortableDoc(document) }
  await hydratePortableDoc(document)
  expect(second).toMatchObject({ mermaid: 0 })
  expect(drawn).toEqual(['one', 'two'])
  expect(shown()).toEqual(['72x20 default one', '72x20 default two'])
})

it('keeps the size when the reader leaves the tab while it is being drawn', async () => {
  document.body.innerHTML = strip('tabs', pre('one') + pre('two'), 'B')
  afterFirst = () => click(1)
  await hydratePortableDoc(document)
  expect(shown()).toEqual(['72x20 default one', '72x20 default two'])
})

it('a broken diagram in a closed tab rejects, and the next one is still drawn', async () => {
  document.body.innerHTML = strip('tabs', 'A', pre('broken') + pre('two'))
  await expect(hydratePortableDoc(document)).rejects.toBe(syntaxError)
  expect(shown()).toEqual([null, '72x20 default two'])
})

it('repaints a diagram in a closed tab at full size when the theme changes', async () => {
  document.body.innerHTML = strip('tabs', 'A', pre('one'))
  await hydratePortableDoc(document)
  document.documentElement.dataset.theme = 'dark'
  await vi.waitFor(() => expect(shown()).toEqual(['72x20 dark one']))
})

it('the real mermaid gives every label in a closed tab a size', async () => {
  real = (await vi.importActual<{ default: Mermaid }>('mermaid')).default
  const rect = function (this: Element) {
    return { x: 0, y: 0, left: 0, top: 0, right: 0, bottom: 0, ...measure(this) } as DOMRect
  }
  vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(rect)
  // Read as mermaid writes them: happy-dom loses the labels when the finished
  // SVG goes through mermaid's sanitizer.
  const sizes: string[] = []
  const setAttribute = Element.prototype.setAttribute
  vi.spyOn(Element.prototype, 'setAttribute').mockImplementation(function (this: Element, name, value) {
    if (this.tagName.toLowerCase() === 'foreignobject' && /^(width|height)$/.test(name) && this.textContent) {
      sizes.push(`${this.textContent.trim()} ${name} ${value}`)
    }
    setAttribute.call(this, name, value)
  })
  document.body.innerHTML = strip('tabs', 'A', pre('graph TD; A[Start her] --&gt; B[Slutt her]'))
  expect(await hydratePortableDoc(document)).toMatchObject({ mermaid: 1 })
  for (const label of ['Start her', 'Slutt her']) {
    expect(sizes).toEqual(expect.arrayContaining([`${label} width 72`, `${label} height 20`]))
  }
  expect(sizes.filter((s) => s.endsWith(' 0'))).toEqual([])
})
