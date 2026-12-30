// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'
import { expect, it, vi } from 'vitest'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { LISTS } from '../check/motion.mjs'
import { installHelpers } from '../check/probes.mjs'
import { cascade, lightDark, readSheet } from './dist-cascade.mjs'

function page() {
  const { window: w } = new JSDOM('<body style="color: navy"><main style="color: red"></main>', { runScripts: 'outside-only' })
  const { document: d } = w
  const root = d.querySelector('main')
  const scans = vi.fn(() => [])
  Object.defineProperty(d, 'adoptedStyleSheets', { get: scans })
  d.getAnimations = () => []
  w.HTMLCanvasElement.prototype.getContext = () => null
  // jsdom lacks light-dark(). Pick the arm using the scheme actually assigned to each probe.
  const create = d.createElement.bind(d)
  d.createElement = (tag) => {
    const el = create(tag)
    if (tag === 'div') el.style.cssText = '--ink: teal; --invalid: 4px; --first: rgb(1, 2, 3)'
    if (tag === 'span') {
      const color = Object.getOwnPropertyDescriptor(w.CSSStyleDeclaration.prototype, 'color')
      Object.defineProperty(el.style, 'color', { get: color.get, set(v) { color.set.call(this, lightDark(v, this.colorScheme === 'dark')) } })
    }
    return el
  }
  w.eval(`(${installHelpers})(${JSON.stringify(LISTS)})`)
  return { w, root, body: d.body, h: w.__barkCheck, scans, append: vi.spyOn(d.body, 'append') }
}

it('traces the same ordered values as individual probes in every skin, surface and scheme', () => {
  const { root, h, append } = page()
  const tokens = readFileSync(tokensPath, 'utf8')
  const sheet = readSheet(tokens)
  const names = ['--ink', '--missing', '--invalid', '--paper', '--same']
  let views = 0
  for (const skin of skinNames(tokens)) for (const surface of SURFACES) {
    root.parentElement.dataset.skin = skin
    root.dataset.surface = surface
    const { value } = cascade(sheet)
    root.style.setProperty('--ink', value(root, '--ui-foreground'))
    root.style.setProperty('--paper', value(root, '--ui-background'))
    root.style.setProperty('--invalid', '4px')
    root.style.setProperty('--same', 'currentColor')
    for (const scheme of ['light', 'dark']) {
      root.style.colorScheme = scheme
      const before = names.map((n) => [n, h.resolve(n, root)])
      expect(before[0][1]).not.toBe(before[3][1])
      expect(before.slice(1, 3)).toEqual([['--missing', 'rgb(255, 0, 0)'], ['--invalid', 'rgb(0, 0, 128)']])
      append.mockClear()
      expect(Object.entries(h.trace(root, names).vars)).toEqual(before)
      expect(append).toHaveBeenCalledTimes(1)
      views++
    }
  }
  expect(views).toBeGreaterThan(0)
})

it('keeps the two colour trials in order under one write guard', async () => {
  const old = page()
  const names = ['--first', '--missing', '--invalid', '--ink', '--first']
  const host = old.w.document.createElement('div')
  old.body.append(host)
  const before = names.filter((name) => ['rgb(1, 2, 3)', 'rgb(4, 5, 6)'].map((c) => {
    host.style.color = c
    return old.h.resolve(name, host) !== c
  }).some(Boolean))
  host.remove()
  expect(before).toEqual(['--first', '--invalid', '--ink', '--first'])
  const { h, body, scans, append } = page()
  scans.mockClear()
  expect(h.colourVars(names)).toEqual(before)
  expect(scans).toHaveBeenCalledTimes(2)
  expect(append.mock.calls.length).toBeLessThanOrEqual(3)
  expect(body.childElementCount).toBe(1)
  // A write seen as the page's own would need a frame, unavailable in this DOM.
  await h.toRest()
})

it.each(['trace', 'colourVars'])('%s removes every probe when a colour read throws', (method) => {
  const { w, root, body, h } = page()
  root.style.setProperty('--ink', 'teal')
  const read = w.getComputedStyle
  w.getComputedStyle = (el) => {
    if (el.localName === 'span') {
      expect(el.isConnected).toBe(true)
      expect(body.querySelectorAll('span')).toHaveLength(1)
      expect(body.lastElementChild.matches('span:empty')).toBe(true)
      expect(body.lastElementChild.style.transition).toBe('none')
      throw new Error('probe read failed')
    }
    return read(el)
  }
  const before = body.innerHTML
  expect(() => method === 'trace' ? h.trace(root, ['--ink', '--invalid']) : h.colourVars(['--ink'])).toThrow('probe read failed')
  expect(body.innerHTML).toBe(before)
})
