import { describe, expect, it } from 'vitest'
import { renderPage, SURFACES } from '../build/page.mjs'
import { SHEET_WAITS, waitsFor } from '../build/sheet-waits.mjs'
import { verdict } from '../check/reading.mjs'

const part = { name: 'aa', hash: 'h1', example: '<p>x</p>', json: { family: 'f', element: 'ui-x', summary: 's' } }
const allOn = { pressed: { pass: true }, skins: { pass: true }, schemes: { pass: true }, phone: { pass: true }, noscript: { pass: true } }
const page = (run, extra = {}) =>
  renderPage({ parts: [part], skins: ['a', 'b'], foundation: 'f1', uiSdkVersion: '0', proof: { ranAt: '2026-01-01T00:00:00Z', browser: 'B', foundation: 'f1', parts: { aa: run }, ...extra } })
const lit = (html) => (html.match(/data-on="true"/g) ?? []).length
// A wait planted by the test itself: the sheet's own list is empty today, and these rows hold the machinery that
// lets one through, prints it, and turns red when its text measures worse than it records.
const PLANTED = { skin: 'fjord', scheme: 'light', surface: 'raised', text: '--ui-muted-foreground', ground: '--ui-background', measured: 3.75, needs: 4.5, until: 'the sheet makes muted text on the raised surface readable', task: 'task-0123456789abcdef' }

describe('renderPage notCovered', () => {
  it('prints what a part does not cover in one place under its summary, marking cases as cases, and nothing when it covers all', () => {
    const list = [
      { name: 'ui-x-indicator', why: 'Not on the stage <yet>.' },
      { name: 'ui-x-clear, ui-x-trigger', why: 'Both left out.' },
      { name: 'a value longer than its box', case: true, why: 'Every value fits.' },
    ]
    const html = renderPage({ parts: [{ ...part, json: { ...part.json, notCovered: list } }], skins: ['a'], foundation: 'f1', uiSdkVersion: '0', proof: null })
    expect(html).toContain(
      '<p class="sr-summary">s</p>\n    <div class="sr-not-covered"><p>Not covered</p><ul><li><code>ui-x-indicator</code>: Not on the stage &lt;yet&gt;.</li><li><code>ui-x-clear</code>, <code>ui-x-trigger</code>: Both left out.</li><li>a value longer than its box (case): Every value fits.</li></ul></div>',
    )
    expect(page({ hash: 'h1', lights: allOn })).not.toContain('sr-not-covered')
  })
})

describe('renderPage proof lights', () => {
  it('lights what a passing run proved', () => {
    expect(lit(page({ hash: 'h1', lights: allOn }))).toBe(5)
  })

  it('lights nothing for a part whose run failed, and says so', () => {
    const html = page({ hash: 'h1', lights: allOn, failed: 'page error: boom' })
    expect(lit(html)).toBe(0)
    expect(html).toContain('The last check run failed')
  })

  it('lights nothing when the run logged page errors, says the run failed and lists each error', () => {
    const html = page({ hash: 'h1', lights: allOn, failed: 'page error: boom' }, { errors: ['aa, 1440px: console: boom'] })
    expect(lit(html)).toBe(0)
    expect(html).toContain('The last check run failed')
    expect(html).toContain('<li>aa, 1440px: console: boom</li>')
    const joined = page({ hash: 'h1', lights: allOn }, { errors: ['group 1: console: boom'], runs: [{}, {}] })
    expect(lit(joined)).toBe(0)
    expect(joined).toContain('A check run failed')
  })

  it('prints each wait on the sheet the run measured short, bound to its view and tokens, and drops it when the sheet delivers', () => {
    const w = PLANTED
    const weak = page({ hash: 'h1', lights: allOn, measures: { waits: [{ ...w, now: 3.75 }] } })
    expect(weak).toContain(`waiting on the sheet: --ui-muted-foreground on --ui-background, fjord light on raised, 3.75:1, needs 4.5:1, until the sheet makes muted text on the raised surface readable`)
    expect(weak).toContain(`data-task="${w.task}"`)
    const strong = page({ hash: 'h1', lights: allOn, measures: { waits: [{ ...w, now: 4.6 }] } })
    expect(strong).not.toContain('waiting on the sheet')
  })

  it('counts the elements that carry no paint, from the proof', () => {
    const paintFree = [{ selector: '#aa-a', why: 'w' }, { selector: '#aa-b', why: 'w' }]
    expect(page({ hash: 'h1', lights: allOn, paintFree })).toContain('2 elements carry no paint')
    expect(page({ hash: 'h1', lights: allOn, paintFree: [] })).not.toContain('carry no paint')
  })

  it('says which surfaces the lights were proved on, so any other can show them as not proved', () => {
    const on = (surfaces) => page({ hash: 'h1', lights: Object.fromEntries(Object.entries(allOn).map(([k, l]) => [k, { ...l, surfaces }])) })
    expect(on(['base'])).toContain('data-proved-on="base"')
    expect(on(['base'])).toMatch(/proved on base</)
    expect(on(SURFACES)).toContain(`data-proved-on="${SURFACES.join(' ')}"`)
    expect(on(SURFACES)).toMatch(/proved on every surface</)
  })

  it('binds every wait to one skin, scheme, surface and token pair, with the number it measured', () => {
    for (const w of [...SHEET_WAITS, PLANTED]) {
      expect(Object.keys(w).sort()).toEqual(['ground', 'measured', 'needs', 'scheme', 'skin', 'surface', 'task', 'text', 'until'])
      expect(SURFACES).toContain(w.surface)
      expect(w.measured).toBeLessThan(w.needs)
    }
    expect(waitsFor('fjord', 'light', 'raised', [PLANTED])).toEqual([PLANTED])
    expect(waitsFor('fjord', 'light', 'sunken', [PLANTED])).toEqual([])
    expect(waitsFor('fjord', 'dark', 'raised', [PLANTED])).toEqual([])
  })

  it('lets a text in a wait\'s pair through while it measures no worse than the wait records, and is red by name past it', () => {
    const view = (ratio) => ({ things: [{ kind: 'text', draws: true, share: null, ratio, fits: 0, at: 'span#aa-l "Label"' }], empty: [], unlabelled: [], bounds: { misnamed: [] } })
    const held = verdict(view(3.75), 'fjord light on raised: ', [PLANTED])
    expect(held.fails).toEqual([])
    expect(held.waited.map((x) => x.wait)).toEqual([PLANTED])
    expect(verdict(view(3.7), 'fjord light on raised: ', [PLANTED]).fails).toEqual(['fjord light on raised: drawn text 3.70:1 at span#aa-l "Label", under the 3.75:1 its wait on the sheet records'])
    expect(verdict(view(3.75), 'fjord light on raised: ', []).fails).toEqual(['fjord light on raised: drawn text 3.75:1 at span#aa-l "Label"'])
  })

  it('prints the control boundary it proved, and names the controls that are text-only', () => {
    const html = page({
      hash: 'h1',
      lights: allOn,
      measures: { boundary: { min: 4.61, max: 9.2, at: 'button#aa-s "Save draft"' }, 'boundary:inverse': { min: 3.04, max: 8.9 } },
      textOnly: [{ selector: '[data-variant="ghost"]', controls: ['Cancel', 'Rest'] }],
    })
    expect(html).toContain('control boundary 3.04:1 or more on every control on all 2 surfaces, needs 3:1')
    expect(html).toContain('text-only, no boundary, label held to text rules: Cancel, Rest')
  })
})
