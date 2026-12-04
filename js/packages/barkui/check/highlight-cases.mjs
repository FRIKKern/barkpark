// The selftest's cases for highlighted rows (check/highlight.mjs, docs/PARTS.md "Highlighted rows"): each planted
// break turns the skins light off by its own name. Each runs on the part it breaks, its views narrowed to the drive's
// skin (a states list, proofs.mjs viewSkins), on base: every plant here fails in the first skin's light on base (neutral, the default).
import { appendFileSync, existsSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { each, inDemo } from './plants.mjs'

/** The part's skins light is off, and one of its reasons matches `re`. */
const partSays = (part, re) => (p) => {
  const l = p?.parts?.[part]?.lights?.skins
  return !!l && !l.pass && (l.fails ?? [l.detail ?? '']).some((f) => re.test(f))
}
/** Code in the part's demo, made when the part has none. */
const demoWith = (d, code) => (existsSync(join(d, 'demo.mjs')) ? inDemo(d, code) : writeFileSync(join(d, 'demo.mjs'), `export default function demo(root) {\n${code}\n}\n`))

// The quiet highlight's plants, each on a pinned menu row of its own, and a plain button beside them.
const MENU_ROWS = `
<div data-demo-row inert>
  <span data-demo-label>Planted rows</span>
  <ui-menu-item id="menu-q-clear" data-slot="menu-item" role="menuitem" tabindex="-1" data-highlighted="">Clear</ui-menu-item>
  <ui-menu-item id="menu-q-muted" data-slot="menu-item" role="menuitem" tabindex="-1" data-highlighted="">Muted</ui-menu-item>
  <ui-menu-item id="menu-q-rest" data-slot="menu-item" role="menuitem" tabindex="-1">Rest</ui-menu-item>
  <ui-menu-item id="menu-q-pad" data-slot="menu-item" role="menuitem" tabindex="-1" data-highlighted="">Padded</ui-menu-item>
  <ui-menu-item id="menu-q-faint" data-slot="menu-item" role="menuitem" tabindex="-1" data-highlighted="">Faint</ui-menu-item>
  <button id="menu-q-plain" type="button">Plain</button>
</div>
`
const quietRows = {
  'a highlight with no fill': partSays('menu', /highlighted row 1\.00:1 off its list at ui-menu-item#menu-q-clear "Clear" by its fill, .*needs 1\.12:1 and 0\.03 lightness/),
  'a highlight on --ui-muted, under one step': partSays('menu', /highlighted row 1\.\d\d:1 off its list at ui-menu-item#menu-q-muted "Muted" by its fill, .*needs 1\.12:1/),
  'a row at rest shaded too': partSays('menu', /text-only ui-menu-item#menu-q-rest "Rest" draws its fill at [\d.]+:1/),
  'a highlight that moves the row': partSays('menu', /highlighted row at ui-menu-item#menu-q-pad "Padded" moves/),
  'a plain button on the quiet fill, held to 3:1': partSays('menu', /control boundary 1\.\d\d:1 at button#menu-q-plain "Plain" by its fill, needs 3:1/),
  'a highlight whose words fade under 4.5:1': partSays('menu', /drawn text [\d.]+:1 at ui-menu-item#menu-q-faint/),
}
const barRows = {
  combobox: {
    'a bar left off a combobox row': partSays('combobox', /highlighted row at div#combobox-pin-food "Food" has no ink bar on its leading edge/),
    'a text box that drops aria-controls once its list opens': partSays('combobox', /the keys on the highlight: keys move the highlight to .* while focus stays in input#combobox-section-input .*the row needs the ink bar/),
  },
  command: {
    'a bar laid in flow on a command row': partSays('command', /highlighted row at div#command-pin-highlighted "Italic" moves/),
  },
  autocomplete: {
    "a bar in the row's own fill": partSays('autocomplete', /control boundary 1\.00:1 at div#autocomplete-pin-links "\/docs\/links" by its ink bar against its row's fill, needs 3:1/),
  },
  'trigger-menu': {
    "a bar in the list's ground": partSays('trigger-menu', /control boundary 1\.00:1 at div#trigger-menu-pin-code "Code block" by its ink bar against the list ground, needs 3:1/),
    'a bar placed by left, not by the leading edge': partSays('trigger-menu', /the keys on the highlight: ink bar at div#trigger-menu-pin-code "Code block" is not on the leading edge in RTL/),
  },
}

export const HIGHLIGHT_CASES = [
  {
    name: 'highlighted rows, quiet: a fill under one step, a second shaded row, a row that moves, a faint label and a plain button on the quiet fill each fail by name',
    part: 'menu',
    only: ['skins'],
    layers: true,
    states: ['#menu-page-trigger'],
    plant: (d) => appendFileSync(join(d, 'example.html'), MENU_ROWS),
    css: [
      '#menu-q-clear { background: transparent; }',
      '#menu-q-muted { background: var(--ui-muted); }',
      '#menu-q-rest { background: var(--ui-muted-pressed); }',
      '#menu-q-pad[data-highlighted] { padding-inline-start: 16px; }',
      '#menu-q-faint { color: var(--ui-muted-foreground); }',
      '#menu-q-plain { font: inherit; padding: 4px 8px; border: 0; background: var(--ui-muted-pressed); color: var(--ui-foreground); }',
    ].join('\n'),
    expect: each(quietRows),
  },
  {
    name: 'highlighted rows, the bar: a combobox row with no bar, and a text box that drops aria-controls once its list opens, each fail by name',
    part: 'combobox',
    only: ['skins'],
    layers: true,
    states: ['#combobox-section-input'],
    plant: (d) => demoWith(d, "  { const box = root.querySelector('#combobox-section-input'); new MutationObserver(() => box.hasAttribute('aria-controls') && box.removeAttribute('aria-controls')).observe(box, { attributes: true, attributeFilter: ['aria-controls'] }) }"),
    css: '#combobox-pin-food::before { content: none; }',
    expect: each(barRows.combobox),
  },
  {
    name: 'highlighted rows, the bar: a command row whose bar is laid in flow fails by name',
    part: 'command',
    only: ['skins'],
    states: ['#command-palette-input'],
    css: '#command-pin-highlighted::before { content: none; }\n#command-pin-highlighted[data-highlighted] { border-inline-start: 2px solid var(--ui-foreground); }',
    expect: each(barRows.command),
  },
  {
    name: "highlighted rows, the bar: an autocomplete bar in its row's own fill fails by name",
    part: 'autocomplete',
    only: ['skins'],
    layers: true,
    states: ['#autocomplete-link-input'],
    css: '#autocomplete-pin-links::before { background: var(--ui-muted-pressed); }',
    expect: each(barRows.autocomplete),
  },
  {
    name: "highlighted rows, the bar: a trigger menu bar in the list's ground, and one placed by left, each fail by name",
    part: 'trigger-menu',
    only: ['skins'],
    layers: true,
    states: ['#trigger-menu-note'],
    css: [
      '#trigger-menu-pin-code::before { background: var(--ui-background); }',
      '[data-slot="trigger-menu-item"][data-highlighted]:not([data-disabled])::before { inset-inline-start: auto; left: 0; }',
    ].join('\n'),
    expect: each(barRows['trigger-menu']),
  },
]

/** The rows each case holds, by case (a test can name them). */
export const HIGHLIGHT_ROWS = { quiet: Object.keys(quietRows), ...Object.fromEntries(Object.entries(barRows).map(([k, v]) => [k, Object.keys(v)])) }
