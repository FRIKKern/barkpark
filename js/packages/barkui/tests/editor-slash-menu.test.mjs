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
