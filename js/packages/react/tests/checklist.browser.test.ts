// @vitest-environment happy-dom
/// <reference types="vite/client" />

import { expect, it } from 'vitest'
import sheet from '../dist/paper-surface.css?raw'
import { renderPortableDocument } from '../src/PortableDoc'

it('strikes only the completed words when a task has unfinished children', async () => {
  // Vitest stubs CSS imports in the package's Node suite.
  const css =
    sheet ||
    (await import('node:fs')).readFileSync(
      `${import.meta.dirname}/../dist/paper-surface.css`,
      'utf8',
    )
  const children = [{ type: 'list', task: true, items: [{ text: 'Ship', checked: false }] }]
  const html = renderPortableDocument([
    { type: 'list', task: true, items: [{ text: 'Pack', checked: true, children }] },
  ])
  const root = document.createElement('div')
  root.className = 'bp-paper-surface'
  root.innerHTML = `<style>${css}</style>${html}`
  document.body.append(root)
  try {
    const boxes = root.querySelectorAll<HTMLInputElement>('input')
    expect(Array.from(boxes, (box) => box.checked)).toEqual([true, false])
    const bodies = root.querySelectorAll('.bp-checklist__body')
    expect(Array.from(bodies, (el) => getComputedStyle(el).textDecoration)).toEqual([
      expect.stringContaining('line-through'),
      expect.not.stringContaining('line-through'),
    ])
    expect(Array.from(bodies, (el) => el.textContent)).toEqual(['Pack', 'Ship'])
  } finally {
    root.remove()
  }
})
