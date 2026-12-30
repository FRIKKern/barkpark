// @vitest-environment jsdom
import { test, expect, vi } from 'vitest'
import { readFileSync } from 'node:fs'

// jsdom has no animation timelines or CSS layers. Use the SDK's adopted sheet mode.
document.head.insertAdjacentHTML('beforeend', '<meta property="csp-nonce">')
document.adoptedStyleSheets ??= []
CSSStyleSheet.prototype.replaceSync ??= () => {}
Element.prototype.getAnimations ??= () => []
const { attachSlashMenu } = await import('../editor/slash-menu.mjs')

test('the slash menu only uses the public canvas binding and offer commands', async () => {
  const source = readFileSync(import.meta.dirname + '/../editor/slash-menu.mjs', 'utf8')
  expect(source).not.toMatch(/\b_[a-zA-Z]|ProseMirror|paper-editor\/src|@tiptap/)
  const canvas = document.createElement('bp-paper-canvas')
  const allowed = new Set(['addEventListener', 'removeEventListener', 'getAttribute', 'setAttribute', 'removeAttribute'])
  const boundary = new Proxy(canvas, {
    get(target, key) {
      if (!allowed.has(key)) throw new Error('Private canvas member ' + String(key))
      return target[key].bind(target)
    },
    set() { throw new Error('Unexpected canvas write') },
  })
  const detach = attachSlashMenu(boundary)
  expect(canvas.getAttribute('slash-menu')).toBe('host')
  const input = document.createElement('div')
  input.tabIndex = 0
  input.setAttribute('aria-haspopup', 'dialog')
  document.body.append(input)
  input.focus()
  const controller = new AbortController()
  const choose = vi.fn(() => controller.abort())
  const event = new CustomEvent('bp-canvas-slash-menu', {
    cancelable: true,
    detail: {
      input, rect: { left: 30, top: 30, bottom: 50 }, query: 'head', empty: 'No matches',
      composing: () => false, signal: controller.signal, dismiss: () => controller.abort(),
      items: [{ group: 'Text', label: 'Heading 1', choose }],
    },
  })
  const nested = document.createElement('bp-paper-canvas')
  canvas.append(nested)
  const other = new CustomEvent('bp-canvas-slash-menu', {
    bubbles: true, composed: true, cancelable: true, detail: event.detail,
  })
  nested.dispatchEvent(other)
  expect(other.defaultPrevented).toBe(false)
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  canvas.dispatchEvent(event)
  expect(event.defaultPrevented).toBe(true)
  await vi.waitFor(() => expect(document.querySelector('ui-trigger-menu')?.api.isOpen()).toBe(true))
  expect(document.querySelector('ui-trigger-menu-item')?.textContent).toContain('Heading 1')
  document.querySelector('ui-trigger-menu').dispatchEvent(new CustomEvent('itemselect', { detail: { value: 'empty' } }))
  expect(choose).not.toHaveBeenCalled()
  input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
  expect(choose).toHaveBeenCalledOnce()
  expect(input.hasAttribute('aria-autocomplete')).toBe(false)
  expect(input.getAttribute('aria-haspopup')).toBe('dialog')
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  detach()
  expect(canvas.hasAttribute('slash-menu')).toBe(false)
  input.remove()
})

function slash({ onTestFinished }) {
  const canvas = document.createElement('bp-paper-canvas')
  const input = document.createElement('div')
  input.tabIndex = 0
  canvas.append(input)
  document.body.append(canvas)
  input.focus()
  const detach = attachSlashMenu(canvas)
  const attributes = () => ['aria-controls', 'aria-activedescendant', 'aria-autocomplete', 'aria-haspopup']
    .map((name) => input.getAttribute(name))
  const key = (key) => input.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  let offer
  function send(query, empty) {
    offer?.abort()
    const controller = new AbortController()
    offer = controller
    const dismiss = () => controller.abort()
    canvas.dispatchEvent(new CustomEvent('bp-canvas-slash-menu', {
      cancelable: true,
      detail: {
        input, rect: { left: 30, top: 30, bottom: 50 }, query, empty, composing: () => false,
        signal: controller.signal, dismiss,
        items: empty ? [] : [{ group: 'Text', label: 'Heading', choose: dismiss }],
      },
    }))
    return controller.signal
  }
  async function open(query, empty) {
    send(query, empty)
    await new Promise(setImmediate)
    expect(document.querySelector('ui-trigger-menu')?.api.isOpen()).toBe(true)
    expect(document.querySelector('ui-trigger-menu-item')?.textContent).toBe(empty ?? 'Heading')
    const list = document.querySelector('ui-trigger-menu-list')
    expect(list.querySelector('ui-trigger-menu-item')).toBeTruthy()
    expect(document.getElementById(attributes()[0])).toBe(list)
    expect(attributes().slice(2)).toEqual(['list', 'listbox'])
  }
  onTestFinished(() => {
    detach()
    canvas.remove()
  })
  return { input, key, open, send, detach, attributes, abort: () => offer.abort() }
}

test('Escape restores the editor attributes even when another slash follows immediately', async (t) => {
  const { input, key, open, attributes } = slash(t)
  const original = attributes()
  await open('h')
  key('ArrowDown')
  expect(document.getElementById(attributes()[1])?.textContent).toBe('Heading')
  key('Escape')
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  expect(attributes()).toEqual(original)

  input.setAttribute('aria-haspopup', 'dialog')
  input.setAttribute('aria-autocomplete', 'both')
  input.setAttribute('aria-controls', 'other')
  input.setAttribute('aria-activedescendant', 'current')
  const own = attributes()
  await open('h')
  const first = attributes()[0]
  await open('he')
  expect(attributes()[0]).not.toBe(first)
  key('Escape')
  expect(attributes()).toEqual(own)
  await open('')
  key('Enter')
  await new Promise(setImmediate)
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  expect(attributes()).toEqual(own)
})

test('detaching the binding or cancelling the opening restores the editor', async (t) => {
  const { key, open, send, detach, attributes } = slash(t)
  const original = attributes()
  const cancel = vi.fn((event) => event.preventDefault())
  document.addEventListener('openchange', cancel, { capture: true, once: true })
  expect(send('h').aborted).toBe(true)
  expect(cancel).toHaveBeenCalledOnce()
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  expect(attributes()).toEqual(original)
  await open('h')
  key('ArrowDown')
  detach()
  await new Promise(setImmediate)
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  expect(attributes()).toEqual(original)
})

test('aborting the offer as the editor is destroyed releases the disconnected input', async (t) => {
  const { input, open, abort, attributes } = slash(t)
  const original = attributes()
  await open('h')
  input.remove()
  abort()
  await new Promise(setImmediate)
  expect(document.querySelector('ui-trigger-menu')).toBeNull()
  expect(attributes()).toEqual(original)
})

test('both slash menu announcements give the empty words or the real suggestions', async (t) => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'], shouldClearNativeTimers: true })
  t.onTestFinished(() => vi.useRealTimers())
  const { open, key } = slash(t)
  const empty = 'No blocks match'
  const one = '1 suggestion. Up and Down to choose, Enter to insert'
  function check(words) {
    const regions = ['ui-trigger-menu-status', '[data-ui-sdk-announcer=""]'].map((s) => document.querySelector(s))
    // Also catch an incorrect count that is replaced before the last timer fires.
    const observer = new MutationObserver(() => {})
    for (const region of regions) {
      expect(region?.getAttribute('aria-live')).toBe('polite')
      observer.observe(region, { childList: true })
    }
    vi.runAllTimers()
    const writes = observer.takeRecords().flatMap((r) => [...r.addedNodes])
    observer.disconnect()
    expect(regions.map((r) => r.textContent.trim())).toEqual([words, words])
    for (const node of writes) expect(node.textContent.trim()).toBe(words)
  }
  await open('zzzzzz', empty)
  key('Enter')
  expect(document.querySelector('ui-trigger-menu-item[aria-disabled="true"]')?.textContent).toBe(empty)
  check(empty)
  await open('h')
  check(one)
  await open('he')
  await open('hez', 'Aucun bloc')
  check('Aucun bloc')
})
