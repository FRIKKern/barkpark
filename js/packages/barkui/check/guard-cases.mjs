// The selftest's cases for UI SDK's own sheets (check/guard.mjs UI_SDK_SHEETS): a UI SDK tooltip woken by a press
// step after the page was read grows UI SDK's reset sheet, and that passes; a rule the page writes into that sheet,
// or a sheet of the page's own in UI SDK's form with one value changed, fails by the sheet's name.
import { appendFileSync } from 'node:fs'
import { join } from 'node:path'
import { all, each, edit, failedSay, inDemo, lights } from './plants.mjs'

const row = (d, html) => appendFileSync(join(d, 'example.html'), `<div data-demo-row>\n<span data-demo-label>Tooltip</span>\n${html}\n</div>\n`)
const json = (d, f) => edit(join(d, 'part.json'), (s) => JSON.stringify(f(JSON.parse(s)), null, 2))
const said = (p) => JSON.stringify(p?.parts?.button ?? {})

/** A UI SDK tooltip that sleeps until its button is pressed or hovered, shown at once. */
const TIP = `<ui-tooltip id="button-tip" delay="0">
  <ui-tooltip-trigger><button id="button-tip-open" type="button" aria-labelledby="button-tip-content">B</button></ui-tooltip-trigger>
  <ui-tooltip-content id="button-tip-content" data-slot="tooltip-content" role="tooltip">Bold</ui-tooltip-content>
</ui-tooltip>`
const TIP_LAYER = { box: '#button-tip-content', open: { hover: '#button-tip-open' }, close: { leave: true } }
const WAKE = 'A click on the bold button wakes its tooltip, and UI SDK writes the tooltip into its reset sheet'
// The reset sheet's text, read in the press world (its DOM, none of the page's script). Before the click it does
// not name the tooltip, so the write the guard meets is one UI SDK makes after the page was read.
const STEPS = `
steps.push(
  {
    name: 'Before any press reaches it, UI SDK has not written the tooltip into its reset sheet',
    expect: () => !document.getElementById('ui-sdk-popover-reset')?.textContent.includes('tooltip-content') || 'the tooltip is in the reset sheet already',
  },
  {
    name: ${JSON.stringify(WAKE)},
    click: '#button-tip-open',
    expect: () => document.getElementById('ui-sdk-popover-reset')?.textContent.includes('[data-slot="tooltip-content"]') || 'UI SDK did not write the tooltip into its reset sheet',
  },
)
`
const withTip = all(
  (d) => row(d, TIP),
  (d) => json(d, (j) => ({ ...j, imports: [...j.imports, '@ui-sdk/web/tooltip'], layers: [TIP_LAYER] })),
  (d) => appendFileSync(join(d, 'press.mjs'), STEPS),
)

// Once UI SDK has written the tooltip into its reset sheet, the page adds a rule of its own to that sheet's text.
const INTO_RESET = `new MutationObserver((_, o) => {
  const s = document.getElementById('ui-sdk-popover-reset')
  if (!s || !s.textContent.includes('tooltip-content')) return
  o.disconnect()
  s.textContent += ' #button-after { color: #ff0000 }'
}).observe(document.head, { childList: true, subtree: true, characterData: true })`

// A <style> of the page's own in UI SDK's reset form, one value changed: color: inherit becomes #ff0000.
const LOOKALIKE = `document.head.append(Object.assign(document.createElement('sty' + 'le'), { textContent: '@layer ui-sdk { :where([data-slot="button"][popover]) { inset: auto; width: auto; height: auto; max-width: none; max-height: none; margin: 0; padding: 0; border: 0; overflow: visible; color: #ff0000; background: none } }' }))`

export const GUARD_CASES = [
  {
    name: "the style guard: a UI SDK tooltip woken by a press step grows UI SDK's own reset sheet after the page was read, and that passes",
    only: ['pressed'],
    layers: true,
    green: true,
    plant: withTip,
    expect: each({
      'every press step passed, the tooltip woken among them': (p) => lights(p).pressed?.pass === true && (p?.parts?.button?.steps ?? []).some((s) => s.name === WAKE && s.pass),
      'nothing is styled outside part.css': (p) => !/styled outside part\.css/.test(said(p)),
    }),
  },
  {
    name: "the style guard: a rule the page writes into UI SDK's reset sheet once UI SDK grew it fails by the sheet's name",
    only: ['pressed'],
    layers: true,
    plant: all(withTip, (d) => inDemo(d, INTO_RESET)),
    expect: failedSay(new RegExp(`styled outside part\\.css after step "${WAKE}": .*<style#ui-sdk-popover-reset>`)),
  },
  {
    name: "the style guard: a <style> of the page's own in UI SDK's reset form, one value changed, fails by name",
    only: ['pressed'],
    plant: (d) => inDemo(d, LOOKALIKE),
    expect: failedSay(/styled outside part\.css once the demo ran: a stylesheet the build did not put there \(<style>: @layer ui-sdk/),
  },
]
