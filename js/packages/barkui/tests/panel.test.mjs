import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { JSDOM } from 'jsdom'
import { expect, it } from 'vitest'
import { cascade, readSheet } from './dist-cascade.mjs'

// The count walk replaces the parts with copies of the button. Read the shipped examples there too.
const parts = process.env.BARKUI_SOURCE_PARTS ?? join(import.meta.dirname, '../parts')
const read = (part, file) => readFileSync(join(parts, part, file), 'utf8')
const example = (part) => new JSDOM(read(part, 'example.html')).window.document.body

it('loading is a status without aria-busy', () => {
  const loading = example('empty-state').querySelector('[data-state="loading"]')
  expect(loading.getAttribute('role')).toBe('status')
  expect(loading.getAttribute('aria-busy')).toBeNull()
})

it('the panel examples account for every aria-describedby', async () => {
  for (const [part, count] of [['list-row', 3], ['message-box', 5], ['status-badge', 0], ['empty-state', 0]]) {
    const root = example(part)
    expect(root.querySelectorAll('[aria-describedby]'), part).toHaveLength(count)
    if (count) {
      const { steps } = await import(join(parts, part, 'press.mjs'))
      const check = steps.find((step) => step.name.includes('aria-describedby'))
      expect(check, part + ' needs an aria-describedby step').toBeDefined()
      expect(check.expect(root), part).toBe(true)
    }
  }
})

it('badges and messages use the sheet’s tone names', () => {
  const tones = (part) => [...example(part).querySelectorAll(`[data-slot="${part}"]`)].map((el) => el.dataset.tone)
  expect(tones('status-badge')).toEqual(['success', 'warning', 'danger', 'off', 'success', 'warning'])
  expect(tones('message-box')).toEqual(['info', 'success', 'warning', 'danger', undefined])
})

it('only an omitted tone defaults to info', () => {
  const look = cascade(readSheet(':root { --bark-info-soft: blue; --ui-background: white; }' + read('message-box', 'part.css')))
  const fill = (tone) => {
    const box = example('message-box').querySelector('[data-slot="message-box"]')
    if (tone) box.dataset.tone = tone
    else box.removeAttribute('data-tone')
    return look.value(box, 'background-color')
  }
  expect(fill('info')).toBe('blue')
  expect(fill()).toBe('blue')
  expect(fill('unknown')).toBe('white')
})
