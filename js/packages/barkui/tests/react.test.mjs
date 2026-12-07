import { readFileSync } from 'node:fs'
import { createElement as e } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { describe, expect, it } from 'vitest'
import * as react from '@barkpark/barkui/react'
import { componentForTag } from '../react/components.mjs'
import { discoverParts } from '../build/parts.mjs'
import { LIGHTS, renderPage } from '../build/page.mjs'
import { registrationFiles, registrationPaths } from '../sdk/registrations.mjs'
import { fileURLToPath } from 'node:url'

const cases = [
  ['button', 'ui-button',
    e(react.Button, { disabled: true, 'pending-announcement': 'Saving' },
      e('button', { 'data-slot': 'button', type: 'button', disabled: true }, 'Save')),
    '<ui-button disabled="" pending-announcement="Saving"><button data-slot="button" type="button" disabled="">Save</button></ui-button>'],
  ['text-field', 'ui-field',
    e(react.TextField, { invalid: true },
      e(react.TextFieldLabel, { 'data-slot': 'field-label' }, 'Title'),
      e(react.TextFieldInput, { required: true }, e('input', { 'data-slot': 'input', defaultValue: 'Draft', required: true })),
      e(react.TextFieldDescription, { 'data-slot': 'field-description' }, 'Page title'),
      e(react.TextFieldError, { 'data-slot': 'field-error' }, 'Title is required')),
    '<ui-field invalid=""><ui-field-label data-slot="field-label">Title</ui-field-label><ui-input required=""><input data-slot="input" required="" value="Draft"/></ui-input><ui-field-description data-slot="field-description">Page title</ui-field-description><ui-field-error data-slot="field-error">Title is required</ui-field-error></ui-field>'],
  ['select', 'ui-select',
    e(react.Select, { 'default-value': 'a' },
      e(react.SelectTrigger, null, e('button', { type: 'button', 'data-slot': 'select-trigger' }, e(react.SelectValue))),
      e(react.SelectContent, null, e(react.SelectItem, { value: 'a' }, 'A', e(react.SelectItemIndicator)))),
    '<ui-select default-value="a"><ui-select-trigger><button type="button" data-slot="select-trigger"><ui-select-value></ui-select-value></button></ui-select-trigger><ui-select-content><ui-select-item value="a">A<ui-select-item-indicator></ui-select-item-indicator></ui-select-item></ui-select-content></ui-select>'],
  ['dialog', 'ui-dialog',
    e(react.Dialog, null,
      e(react.DialogTrigger, null, e('button', { type: 'button' }, 'Rename')),
      e(react.DialogContent, null, e(react.DialogTitle, null, 'Rename page'),
        e(react.DialogDescription, null, 'Choose a title'), e(react.DialogClose, null, e('button', { type: 'button' }, 'Cancel')))),
    '<ui-dialog><ui-dialog-trigger><button type="button">Rename</button></ui-dialog-trigger><ui-dialog-content><ui-dialog-title>Rename page</ui-dialog-title><ui-dialog-description>Choose a title</ui-dialog-description><ui-dialog-close><button type="button">Cancel</button></ui-dialog-close></ui-dialog-content></ui-dialog>'],
  ['menu', 'ui-menu',
    e(react.Menu, null,
      e(react.MenuTrigger, null, e('button', { type: 'button' }, 'Actions')),
      e(react.MenuContent, null, e(react.MenuItem, { value: 'move', disabled: true }, 'Move'))),
    '<ui-menu><ui-menu-trigger><button type="button">Actions</button></ui-menu-trigger><ui-menu-content><ui-menu-item value="move" disabled="">Move</ui-menu-item></ui-menu-content></ui-menu>'],
  ['tabs', 'ui-tabs',
    e(react.Tabs, { 'default-value': 'overview', orientation: 'vertical' },
      e(react.TabsList, { 'aria-label': 'Dashboard' },
        e(react.TabsTab, { value: 'overview' }, e('button', { type: 'button' }, 'Overview')), e(react.TabsIndicator)),
      e(react.TabsPanel, { value: 'overview' }, 'Overview panel')),
    '<ui-tabs default-value="overview" orientation="vertical"><ui-tabs-list aria-label="Dashboard"><ui-tabs-tab value="overview"><button type="button">Overview</button></ui-tabs-tab><ui-tabs-indicator></ui-tabs-indicator></ui-tabs-list><ui-tabs-panel value="overview">Overview panel</ui-tabs-panel></ui-tabs>'],
]

describe('BarkUI React', () => {
  it.each(cases)('renders %s from its UI SDK elements with the authored slots and attributes', (_name, tag, element, html) => {
    expect(element.type).toBe(componentForTag(tag))
    expect(renderToStaticMarkup(element)).toBe(html)
  })

  it('registers the same UI SDK entries and uses the same component tags as the Web parts', () => {
    const parts = discoverParts()
    const faces = parts.filter((p) => p.json.react)
    const expected = new Map(cases.map(([name, tag]) => [name, tag]))
    const imports = new Set([...readFileSync(new URL('../react/index.mjs', import.meta.url), 'utf8')
      .matchAll(/^import '\.\.\/sdk\/([^']+)'$/gm)].map(([, path]) => path))
    for (const file of imports) expect(registrationFiles).toContain(file)
    const registered = [...imports].map((file) => fileURLToPath(new URL(`../sdk/${file}`, import.meta.url)))

    // The part-count walk keeps the button and copies under synthetic names.
    // Every real part present must opt in exactly where the React API has a face.
    expect(faces.length).toBeGreaterThan(0)
    for (const part of parts) {
      const tag = expected.get(part.name)
      if (tag) {
        expect(part.json.react, part.name).toBe(true)
        expect(part.json.element, part.name).toBe(tag)
      }
      if (!part.json.react) continue
      expect(componentForTag(part.json.element), part.name).toBeDefined()
      for (const path of registrationPaths([part])) expect(registered, part.name).toContain(path)
      for (const [, element] of part.example.matchAll(/<(ui-[\w-]+)/g))
        expect(componentForTag(element), part.name).toBeDefined()
    }
  })

  it('prints one stage and one set of proof lights for the two faces', () => {
    const parts = discoverParts()
    const lights = Object.fromEntries(LIGHTS.map(([key]) => [key, { pass: key !== 'phone' }]))
    const proof = {
      foundation: 'test', browser: 'Chromium', ranAt: '2026-12-07T00:00:00Z',
      parts: Object.fromEntries(parts.map(({ name, hash }) => [name, { hash, lights }])),
    }
    const html = renderPage({ parts, proof, foundation: proof.foundation, skins: ['neutral'], uiSdkVersion: 'test' })
    expect(html.match(/name="face"/g)).toHaveLength(2)
    for (const part of parts) {
      const section = html.split(`id="part-${part.name}"`)[1].split('</section>')[0]
      expect(section.match(new RegExp(`data-part="${part.name}"`, 'g'))).toHaveLength(1)
      expect(section.includes('data-react-face=""')).toBe(!!part.json.react)
      expect(section.match(/data-light="/g)).toHaveLength(LIGHTS.length)
      expect(section).toContain('data-light="phone" data-on="false"')
      expect(section).toContain('data-light="pressed" data-on="true"')
    }
  })
})
