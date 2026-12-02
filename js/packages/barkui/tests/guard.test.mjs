// The style guard (check/guard.mjs) lets through UI SDK's own sheets, known by their text alone: these hold that text
// to what @ui-sdk/core itself writes, and that styleChange passes UI SDK's later writes and names every other change.
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { assertStyles, NOT_IDLE, styleChange, UI_SDK_SHEETS, uiSdkMissing } from '../check/guard.mjs'

const core = (f) => readFileSync(join(dirname(createRequire(import.meta.url).resolve('@ui-sdk/core/package.json')), 'dist', 'foundation', f), 'utf8')

// Sheets as the guard's snapshot gives them: `uiSdk` is what the isolated world found the text to be.
const HIDDEN = { name: '<style#ui-sdk-hidden>', rules: 'hidden text', uiSdk: { hidden: true } }
const reset = (...slots) => ({ name: '<style#ui-sdk-popover-reset>', rules: `reset ${slots.join(' ')}`, uiSdk: { slots } })
const BUILD = [{ name: 'barkui.css', rules: 'build', uiSdk: null }]
const snap = (...sheets) => ({ sheets: [...BUILD, ...sheets], adopted: [], animated: [] })

describe('UI SDK’s own sheets', () => {
  it('are held to the text @ui-sdk/core writes: its hidden sheet and its popover reset', () => {
    expect(core('platform/style.js')).toContain(`"ui-sdk-hidden",\n    '${UI_SDK_SHEETS.hidden}'`)
    const popup = core('popups/popup.js')
    expect(popup).toContain('writeStyle(doc, "ui-sdk-popover-reset", reset.css)')
    expect(popup).toContain('reset.css = `' + UI_SDK_SHEETS.reset[0] + '${[...known].map((selector) => `${selector}[popover]`).join(", ")}' + UI_SDK_SHEETS.reset[1] + '`')
  })

  it('pass when UI SDK writes them after the baseline, or grows its reset', () => {
    expect(styleChange(snap(), snap(HIDDEN, reset('[data-slot="menu-content"]')))).toBeNull()
    expect(styleChange(snap(reset('a')), snap(reset('a', 'b')))).toBeNull()
    expect(styleChange(snap(HIDDEN, reset('a')), snap(reset('a', 'b'), HIDDEN))).toBeNull()
  })

  it('name every other change: a rule the page writes into one, a reset that lost a selector, a sheet gone, a sheet of the page’s own', () => {
    const written = { ...reset('a', 'b'), rules: 'reset a b, and a rule', uiSdk: null }
    expect(styleChange(snap(reset('a')), snap(written))).toBe('the rules changed in a <style#ui-sdk-popover-reset> sheet')
    expect(styleChange(snap(), snap(written))).toMatch(/^a stylesheet the build did not put there \(<style#ui-sdk-popover-reset>: /)
    expect(styleChange(snap(HIDDEN), snap({ ...HIDDEN, rules: 'hidden text, and a rule', uiSdk: null }))).toBe('the rules changed in a <style#ui-sdk-hidden> sheet')
    expect(styleChange(snap(reset('a', 'b')), snap(reset('b')))).toBe('the rules changed in a <style#ui-sdk-popover-reset> sheet')
    expect(styleChange(snap(reset('a')), snap(HIDDEN))).toBe('a stylesheet the build put there is gone (<style#ui-sdk-popover-reset>)')
    expect(styleChange(snap(), snap(HIDDEN, { name: '<style>', rules: '#x { color: red }', uiSdk: null }))).toBe('a stylesheet the build did not put there (<style>: #x { color: red })')
    expect(styleChange(snap(), { ...snap(), sheets: [] })).toBe('a stylesheet the build put there is gone (barkui.css)')
  })

  it('are waited for only when one the baseline holds is missing from the page, which UI SDK may not have written yet', () => {
    expect(uiSdkMissing(snap(reset('a')), snap())).toBe(true)
    expect(uiSdkMissing(snap(HIDDEN, reset('a')), snap(reset('a')))).toBe(true)
    expect(uiSdkMissing(snap(reset('a')), snap(reset('a', 'b')))).toBe(false)
    expect(uiSdkMissing(snap(reset('a', 'b')), snap(reset('b')))).toBe(false)
    expect(uiSdkMissing(snap(), snap())).toBe(false)
    expect(uiSdkMissing(snap(), { ...snap(), sheets: [] })).toBe(false)
  })

  it('wait only when a missing UI SDK sheet is the first read’s one finding, and judge the read made after the wait', async () => {
    // A page as assertStyles reads it: `first` at once, `idle` once the page has been idle (null when it never was).
    const page = (first, idle) => {
      const calls = []
      return { calls, barkStyles: async (wait = false) => (calls.push(wait), wait ? idle : first) }
    }
    const rogue = { name: '<style>', rules: '#x { color: red }', uiSdk: null }
    const written = page(snap(), snap(reset('a')))
    await expect(assertStyles(written, snap(reset('a')), 'once the demo ran')).resolves.toBeUndefined()
    expect(written.calls).toEqual([false, true])
    const removed = page(snap(), snap())
    await expect(assertStyles(removed, snap(reset('a')), 'once the demo ran')).rejects.toThrow('styled outside part.css once the demo ran: a stylesheet the build put there is gone (<style#ui-sdk-popover-reset>)')
    const starved = page(snap(), null)
    await expect(assertStyles(starved, snap(reset('a')), 'once the demo ran')).rejects.toThrow(`is gone (<style#ui-sdk-popover-reset>); ${NOT_IDLE}`)
    const both = page(snap(rogue), snap(reset('a')))
    await expect(assertStyles(both, snap(reset('a')), 'once the demo ran')).rejects.toThrow('a stylesheet the build did not put there (<style>: #x { color: red })')
    expect(both.calls).toEqual([false])
    const present = page(snap(reset('a'), rogue), snap(reset('a')))
    await expect(assertStyles(present, snap(reset('a')), 'once the demo ran')).rejects.toThrow('a stylesheet the build did not put there (<style>')
    expect(present.calls).toEqual([false])
  })
})
