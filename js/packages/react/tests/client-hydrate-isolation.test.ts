// @vitest-environment happy-dom
// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { afterEach, expect, it, vi } from 'vitest'

const syntaxError = new Error('invalid diagram')
let theme: string

vi.mock('mermaid', () => ({
  default: {
    initialize(config: { theme: string }) {
      theme = config.theme
    },
    // Like mermaid 11: a broken diagram is noted, the rest are drawn, and the
    // first error is thrown at the end.
    async run({ nodes }: { nodes: HTMLElement[] }) {
      let failed: Error | undefined
      for (const node of nodes) {
        if (node.dataset.processed === 'true') continue
        node.dataset.processed = 'true'
        if (node.textContent === 'broken') failed ??= syntaxError
        else node.textContent = theme
      }
      if (failed) throw failed
    },
  },
}))

vi.mock('asciinema-player', () => ({
  create(src: string, el: HTMLElement) {
    if (src === '/bad.cast') throw new Error('cannot mount')
    el.innerHTML = '<div class="ap-terminal"></div>'
  },
}))

const { hydratePortableDoc, stopMermaidThemeWatch } = await import('../src/client')

afterEach(() => {
  stopMermaidThemeWatch(document)
  vi.restoreAllMocks()
  document.documentElement.removeAttribute('data-theme')
  document.body.innerHTML = ''
})

const tabs = ['tabs', 'code-tabs'].map((kind) => `
  <div class="bp-${kind}">
    <button class="bp-${kind}__tab" data-lang="a">A</button>
    <button class="bp-${kind}__tab" data-lang="b">B</button>
    <div class="bp-${kind}__panel" data-lang="a">A</div>
    <div class="bp-${kind}__panel" data-lang="b">B</div>
  </div>`).join('')

it('both tab strips switch synchronously, before either media import resolves', async () => {
  document.body.innerHTML = tabs + '<pre class="mermaid">graph TD</pre>' +
    '<div class="bp-asciicast" data-cast-src="/ok.cast"></div>'
  const pending = hydratePortableDoc(document)
  for (const strip of document.querySelectorAll('.bp-tabs, .bp-code-tabs')) {
    strip.querySelectorAll('button')[1]!.click()
    expect.soft(Array.from(strip.querySelectorAll('div'), (p) => p.hidden)).toEqual([true, false])
  }
  expect(await pending).toMatchObject({ tabs: 1, codeTabs: 1, mermaid: 1, asciicast: 1 })
})

it('rejects with the diagram error but still connects tabs and re-themes later diagrams', async () => {
  document.documentElement.dataset.theme = 'light'
  document.body.innerHTML = tabs + '<pre class="mermaid">broken</pre><pre class="mermaid">graph TD</pre>'
  const good = document.querySelectorAll('pre')[1]!
  await expect(hydratePortableDoc(document)).rejects.toBe(syntaxError)
  expect.soft(document.querySelectorAll('[data-hydrated="true"]')).toHaveLength(2)
  expect.soft(good.textContent).toBe('default')
  document.documentElement.dataset.theme = 'dark'
  await vi.waitFor(() => expect(good.textContent).toBe('dark'))
})

it('counts a failed recording without blocking the next one or a diagram', async () => {
  document.body.innerHTML = '<div class="bp-asciicast" data-cast-src="/bad.cast"></div>' +
    '<div class="bp-asciicast" data-cast-src="/ok.cast"></div><pre class="mermaid">graph TD</pre>'
  expect(await hydratePortableDoc(document)).toMatchObject({
    asciicastMounted: 2, asciicastFailed: 1, asciicast: 1, mermaid: 1,
  })
  expect(document.querySelector('.bp-asciicast__fallback')).not.toBeNull()
})

it('stopping before the first await finishes leaves no theme listeners', async () => {
  document.documentElement.dataset.theme = 'light'
  const mq = window.matchMedia('(prefers-color-scheme: dark)')
  vi.spyOn(window, 'matchMedia').mockReturnValue(mq)
  const add = vi.spyOn(mq, 'addEventListener')
  const remove = vi.spyOn(mq, 'removeEventListener')
  document.body.innerHTML = '<pre class="mermaid">graph TD</pre>'
  const pending = hydratePortableDoc(document)
  stopMermaidThemeWatch(document)
  await pending
  expect(remove.mock.calls).toEqual(add.mock.calls)
  document.documentElement.dataset.theme = 'dark'
  await new Promise((resolve) => setTimeout(resolve, 0))
  expect(document.querySelector('pre')!.textContent).toBe('default')
})

it('uses the current theme if it changes while Mermaid is loading', async () => {
  document.documentElement.dataset.theme = 'light'
  document.body.innerHTML = '<pre class="mermaid">graph TD</pre>'
  const pending = hydratePortableDoc(document)
  document.documentElement.dataset.theme = 'dark'
  await pending
  expect(document.querySelector('pre')!.textContent).toBe('dark')
})
