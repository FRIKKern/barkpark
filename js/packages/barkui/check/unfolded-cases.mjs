// Selftest cases that outgrew the share of the one limit a case may take (check/capacity.mjs), each unfolded into
// runs: every surface read, real states held to their pins, and a checked box. A run reads only what its rows need, so each
// is cheaper than the one case was; every row the case held is in exactly one run (tests/unfold.test.mjs).
import { appendFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { UNNAMED } from './layers.mjs'
import { all, both, drawnOff, DRAWN, each, edit, esc, failedSay, inCss, inDemo, reasons, says, skinsSay } from './plants.mjs'

// Every surface read: one run per surface but base, made by one rule from the page's list of surfaces (each run also
// reads base). A row that names a surface is held in that surface's run, with its plant; a row that names no surface
// is held in every run, on that run's own read, and each of those rows has a plant on each surface that must be red
// there, so it is known to read that surface: N of M, M the plant list's length.
// Fields in UI SDK's own look: a placeholder in muted text on the field's background in an input and in a textarea,
// elements that draw no children, and one on another ground. The planted field and the planted label are the plants
// of the rows every surface holds; those rows read every other field and element.
const FIELDS = (d) =>
  edit(join(d, 'example.html'), (s) =>
    `${s}\n<div data-demo-row>\n  <span data-demo-label>Fields</span>\n  <input id="button-ph-muted" data-slot="input" placeholder="Muted">\n  <input id="button-ph-other" data-slot="input" placeholder="Other ground">\n  <textarea id="button-ph-area" data-slot="textarea" placeholder="Muted, in a textarea"></textarea>\n  <input id="button-ph-planted" data-slot="input" placeholder="Planted">\n  <span id="button-grown">Grown</span>\n</div>\n`)
const PLACEHOLDER = (ids) => new RegExp(`at (${ids}) ""::placeholder`)
const GROWN = /a reader put a child into (\S+)/
/** The rows, each with the surface it names (none: every surface's run holds it) and its plant. */
const SURFACE_ROWS = {
  'a label gone on raised': { on: 'raised', css: '.sr-stage[data-surface="raised"] #button-secondary { --bark-button-fg: var(--bark-button-bg); }', holds: both(new RegExp(`on raised: .*${DRAWN} at button#button-secondary`)) },
  'a label gone on inverse': { on: 'inverse', css: '.sr-stage[data-surface="inverse"] #button-secondary { --bark-button-fg: var(--bark-button-bg); }', holds: both(new RegExp(`on inverse: .*${DRAWN} at button#button-secondary`)) },
  'a second skin short on inverse': { on: 'inverse', css: 'html[data-skin="evergreen"][data-color-scheme="dark"] .sr-stage[data-surface="inverse"] [data-demo-label] { color: var(--ui-border); }', holds: says('schemes', /evergreen dark on inverse: drawn text [\d.]+:1 at span/) },
  'a placeholder on another ground stays red': { on: 'sunken', css: '#button-ph-other { background: var(--ui-primary); }', holds: says('skins', /on sunken: drawn text [\d.]+:1 at input#button-ph-other ""::placeholder/) },
  'a placeholder in muted text on its field reads, in an input and in a textarea': {
    holds: (p) => !['skins', 'schemes'].some((l) => reasons(p, l).some((f) => PLACEHOLDER('input#button-ph-muted|textarea#button-ph-area').test(f))),
    plant: (s) => ({
      css: `.sr-stage[data-surface="${s}"] #button-ph-planted { --ui-muted-foreground: var(--ui-border); }`,
      red: (p) => ['skins', 'schemes'].some((l) => reasons(p, l).some((f) => f.includes(` on ${s}: `) && PLACEHOLDER('input#button-ph-planted').test(f))),
    }),
  },
  'no reader puts a child into an element it measures': {
    holds: (p) => !['skins', 'schemes'].some((l) => reasons(p, l).some((f) => GROWN.test(f) && GROWN.exec(f)[1] !== 'span#button-grown')),
    plant: (s) => ({
      demo: `{ const g = root.querySelector('#button-grown'); const tick = () => { if (root.getAttribute('data-surface') === '${s}') { g.append(document.createElement('i')); g.lastChild.remove() } requestAnimationFrame(tick) }; requestAnimationFrame(tick) }`,
      red: (p) => ['skins', 'schemes'].some((l) => reasons(p, l).some((f) => f.includes(` on ${s}: `) && GROWN.test(f) && GROWN.exec(f)[1] === 'span#button-grown')),
    }),
  },
}
/** The surfaces the family reads, each in a run of its own: the page's list but base, which every run reads. */
const FAMILY = SURFACES.filter((s) => s !== 'base')
const rowsOn = (s) => Object.entries(SURFACE_ROWS).filter(([, r]) => r.on === s)
const everyRun = Object.entries(SURFACE_ROWS).filter(([, r]) => !r.on)
/** Each row every surface holds, planted on each surface. */
export const SURFACE_PLANTS = FAMILY.flatMap((s) => everyRun.map(([name, r]) => ({ row: name, on: s, ...r.plant(s) })))
const plantsOn = (s) => SURFACE_PLANTS.filter((x) => x.on === s)
export const SURFACE_CASES = FAMILY.map((s) => ({
  name: `every surface read, ${s}: each row that names ${s}, and each row every surface holds, read on ${s} with its plant there red`,
  only: ['skins', 'schemes'],
  surfaces: [s],
  plant: all(FIELDS, ...plantsOn(s).filter((x) => x.demo).map((x) => (d) => inDemo(d, x.demo))),
  css: [...rowsOn(s).map(([, r]) => r.css), ...plantsOn(s).filter((x) => x.css).map((x) => x.css)].join('\n'),
  expect: async (p, ...a) => {
    const rows = await each(Object.fromEntries([...rowsOn(s), ...everyRun].map(([name, r]) => [name, r.holds])))(p, ...a)
    const red = plantsOn(s).filter((x) => x.red(p))
    for (const x of plantsOn(s)) if (!red.includes(x)) console.log(`    the plant for "${x.row}" on ${s} is not red`)
    console.log(`    plants of the rows every surface holds, on ${s}: ${red.length} of ${plantsOn(s).length} red (${SURFACE_PLANTS.length} in all)`)
    return rows && plantsOn(s).length > 0 && red.length === plantsOn(s).length
  },
}))

// Real states held to their pins (states.mjs, coverage.mjs), in five runs and the narrowed drive's two guards: what the skins draw while a state holds;
// pending held at rest, in both wide views; what the press steps reach; the rules nothing reads, which only a run of every light can say; and a run of
// one light, which names none.
/** Code in the part's demo, made when the part has none. */
const demoWith = (d, code) => (existsSync(join(d, 'demo.mjs')) ? inDemo(d, code) : writeFileSync(join(d, 'demo.mjs'), `export default function demo(root) {\n${code}\n}\n`))
const PENDING = inCss('[data-slot="button"][data-pending] { --bark-button-fg: var(--bark-button-bg); }')
// The rules nothing reads need one part's whole stage read in every light. On CI's runner the button's whole stage read
// over a case's share (51.1 s, job 137055045043, head fd892b277d) and tabs' under it (36.6 s at most, jobs 137145922899,
// 137147560280 and 137149623669, head 0f6c725778). The case names tabs by its key; another part's stage is read on
// CI's runner before it takes tabs' place. A rule that applies to nothing, and a dead branch beside one that applies at
// every reading.
const DEAD = inCss('[data-slot="tabs-tab"][data-size="xl"] { gap: 0; }')
const DEAD_BRANCH = inCss('[data-slot="tabs-tab"], [data-slot="tabs-tab"][data-variant="huge"] { padding-inline: 0.75rem; }')
// A skin whose views a narrowed drive does not read (the drive's own are the first, proofs.mjs driveSkins), and a
// label gone in its light view alone: a row that needs that view finds nothing there.
const UNREAD_SKIN = skinNames(readFileSync(tokensPath, 'utf8'))[1]
const UNREAD_PLANT = `html[data-skin="${UNREAD_SKIN}"][data-color-scheme="light"] #button-after { --bark-button-fg: var(--bark-button-bg); }`
const needsUnread = skinsSay(new RegExp(`^${UNREAD_SKIN} light on base: .*at button#button-after "Duplicate"`))
const MEDIUM_BUTTON = '[data-demo-row]:nth-child(4) > ui-button:nth-child(3) > [data-slot="button"]'
const SECOND_HOVER = 'a hover on a second control of its kind'
// Each hover row supplies the live control it reads and its assertion on the resulting proof.
const hoverRows = {
  [SECOND_HOVER]: ['#button-after', skinsSay(/real hover on button#button-after "Duplicate": .*no pinned row shows this change/)],
  'a hover through :nth-child on a later control': [MEDIUM_BUTTON, skinsSay(/real hover on button "Medium": .*no pinned row shows this change/)],
  'the hover, drawn on every control it applies to': ['#button-after', skinsSay(/hover held on every live control it applies to, .*: text does not draw at button#button-after "Duplicate"/)],
  'the pin unlike the real state on the control itself': ['#button-destructive', skinsSay(/real hover on button#button-destructive "Delete": .* where the control pinned /)],
  'a hover that only dark shows': ['#button-save', skinsSay(/hover held on every live control it applies to, \w+ dark on base: .*at button#button-save "Save changes"/)],
  'an uppercase :HOVER the pin never shows': ['#button-primary', skinsSay(/real hover on button#button-primary "Publish": .*no pinned row shows this change/)],
  'a hover on the host': ['#button-destructive', skinsSay(/real hover on button#button-destructive "Delete": .*no pinned row shows this change/)],
  'a tooltip open only while a driven state holds, named by no layer': ['#button-after', skinsSay(new RegExp(`^real hover on button#button-after "Duplicate": ${esc(UNNAMED('div#button-hover-tip "Shown on hover"'))}$`))],
}
const hoverSelectors = Object.fromEntries(Object.entries(hoverRows).map(([name, [selector]]) => [name, selector]))
const stateRows = {
  drawn: {
    ...Object.fromEntries(Object.entries(hoverRows).map(([name, [, check]]) => [name, check])),
    // The run reads the views of the drive's skin alone: the skins it leaves are named, so no row that needs one is
    // green by finding nothing.
    'the skins whose views the run does not read, named': skinsSay(/^this run reads the views of \w+ alone: \w+(, \w+)* go unread$/),
    // The plant: a label gone in a view the run does not read. The row that needs that view is red by its name.
    "a row that needs a view of a skin the run does not read, red by its name": async (p) => {
      const red = !(await needsUnread(p))
      console.log(`    the row that needs the ${UNREAD_SKIN} light view: ${red ? 'red, by its name' : 'caught'}`)
      return red
    },
  },
  pending: {
    'pending held at rest, in every view': drawnOff('button "Saving"'),
  },
  steps: {
    'pending reached by the steps': (p) => (p.parts.button.steps ?? []).some((st) => /drawn after this step, .*at button#button-save "Save changes"/.test(st.detail)),
    // Held only by the look after the press step's own input: its result is the sentence alone; a reading after
    // the step would say "drawn after this step, …" first.
    'a box open only after a press step, named by no layer': (p) => (p.parts.button.steps ?? []).some((st) => st.name === 'Space activates it' && st.detail === UNNAMED('div#button-press-tip "Shown on Space"')),
  },
  unread: {
    'a rule nothing reads': (p) => (p.parts.tabs?.unread ?? []).some((u) => u.startsWith('a rule nothing read: [data-slot="tabs-tab"][data-size="xl"]')),
    'a branch nothing reads, beside one that is read': (p) => (p.parts.tabs?.unread ?? []).some((u) => u.startsWith('a branch nothing read: [data-slot="tabs-tab"][data-variant="huge"], of ')),
    // Nothing else goes wrong in that run: no light goes off and no page errs (the part fails first for its first
    // unread line, check.mjs), every press step passes, and nothing but the two planted rules goes unread.
    'every light passes but for the rules nothing reads': (p) => p.parts.tabs?.failed === p.parts.tabs?.unread?.[0] && p.parts.tabs?.steps?.length > 0 && p.parts.tabs?.steps.every((st) => st.pass),
    'nothing else is unread': (p) => (p.parts.tabs?.unread ?? []).length === 2,
  },
  oneLight: {
    // The other side of the rule the unread rows hold: a run without every light names no rule unread, not even
    // one that applies to nothing.
    'a run without every light names no rule unread': (p) => !!p?.parts.tabs && !p.parts.tabs.unread,
  },
}
// Use the live UI SDK toolbar: a press on Link moves the stop from Bold, while release outside it takes no action.
const toolbarPress = {
  part: 'toolbar',
  only: ['skins'],
  states: true,
}
const toolbarActive = inCss('[data-slot="toolbar-button"]:active:not([data-disabled]) { background-color: var(--ui-muted-pressed); }')
export const STATE_CASES = [
  {
    ...toolbarPress,
    name: 'a held press on a roving toolbar can show its active look',
    green: true,
    plant: toolbarActive,
    expect: (p) => p?.parts.toolbar.lights.skins.pass === true,
  },
  {
    ...toolbarPress,
    name: 'a held press on a roving toolbar that changes another attribute stays red',
    plant: all(
      toolbarActive,
      (d) => demoWith(d, "root.querySelector('#toolbar-link').addEventListener('pointerdown', () => root.querySelector('#toolbar-bold').setAttribute('data-demo-seen', ''))"),
    ),
    expect: (p) => {
      const light = p?.parts.toolbar.lights.skins
      return !!light && !light.pass && light.fails?.some((f) => /real hover and active on button#toolbar-link "Link": button#toolbar-bold "Bold" is left with other attributes .*data-demo-seen.*must leave the stage as it found it/.test(f))
    },
  },
  {
    name: 'states, as drawn: a state on any control of its kind, and a box open only while a driven state holds, each fail by name',
    only: ['skins'],
    layers: true,
    states: { state: 'hover', rows: hoverSelectors },
    plant: all(
      // The review's: a second control of the secondary kind.
      inCss('#button-after:hover { --bark-button-hover-fg: var(--bark-button-hover-bg); --bark-button-hover-edge: var(--bark-button-hover-bg); }'),
      // A later control reached by structure alone.
      inCss(`${MEDIUM_BUTTON}:hover { --bark-button-hover-fg: var(--bark-button-hover-bg); }`),
      inCss('#button-save:hover { color: var(--bark-selftest-hover-fg); }'),
      // A box no layer names, open only while the pointer is on the Duplicate button (a driven state).
      (d) => appendFileSync(join(d, 'example.html'), '\n<div data-demo-row><div id="button-hover-tip" popover="manual">Shown on hover</div></div>\n'),
      (d) => inDemo(d, "{ const b = root.querySelector('#button-after'), t = root.querySelector('#button-hover-tip'); b.addEventListener('mouseenter', () => t.showPopover()); b.addEventListener('mouseleave', () => t.hidePopover()) }"),
    ),
    css: [
      // Beyond the walls (this sheet is the selftest's own, and never pinned): the round-8 review's two hover rules,
      // the first kept off the save button, which the dark-only plant above needs proven and held.
      '[data-slot="button"][data-variant="solid"]:HOVER:not([data-disabled], #button-save) { --bark-button-hover-fg: var(--bark-button-hover-bg); }',
      // The live hover matches its pin in light. In dark, its text takes the hover fill's colour.
      '#button-save { --bark-selftest-hover-fg: light-dark(var(--bark-button-hover-fg), var(--bark-button-hover-bg)); }',
      'ui-button:hover > #button-destructive { --bark-button-hover-fg: var(--bark-button-hover-bg); --bark-button-hover-edge: var(--bark-button-hover-bg); }',
      UNREAD_PLANT,
    ].join('\n'),
    expect: each(stateRows.drawn),
  },
  // The guards plant an omitted hover row and a cover selector with no live match.
  {
    name: 'states, a narrowed drive: the row of a control the drive leaves out is red by its name, and the driven control is read',
    only: ['skins'],
    states: {
      state: 'hover',
      cover: ['#button-primary'],
      rows: { 'the driven control, read': 'button#button-primary', [SECOND_HOVER]: hoverSelectors[SECOND_HOVER] },
    },
    plant: all(
      inCss('#button-after:hover { --bark-button-hover-fg: var(--bark-button-hover-bg); --bark-button-hover-edge: var(--bark-button-hover-bg); }'),
      inCss('#button-primary:hover { --bark-button-hover-fg: var(--bark-button-hover-bg); }'),
    ),
    expect: each({
      'the driven control, read': skinsSay(/real hover on button#button-primary "Publish": /),
      'the omitted row is the first failure': (p) => {
        const failures = reasons(p, 'skins').filter((f) => f.startsWith('the state drive does not cover the row'))
        return failures.length === 1 && failures[0] === reasons(p, 'skins')[0] && failures[0] === p.parts.button.failed
          && /^the state drive does not cover the row "a hover on a second control of its kind" \(hover on #button-after\)$/.test(failures[0])
      },
      "the left-out control's row, red": async (p) => !(await stateRows.drawn[SECOND_HOVER](p)),
    }),
  },
  {
    name: 'states, a narrowed drive: a selector that matches no live control stops the part by name',
    only: ['skins'],
    states: ['#button-primary', '#button-no-such-control'],
    expect: failedSay(/^the state drive is given #button-no-such-control, which matches no live control of the stage$/),
  },
  {
    // The review's: pending, held at rest. Its rows read the pinned rows the stage draws at rest, so it drives no
    // states (a drive of the button's whole stage costs a run most of a case's share).
    name: 'states, as drawn: pending held at rest fails by name in both wide views',
    only: ['skins', 'schemes'],
    plant: PENDING,
    expect: each(stateRows.pending),
  },
  {
    name: 'states, by the press steps: pending reached by the steps, and a box open only after a press step, each fail by name',
    only: ['pressed'],
    layers: true,
    states: true,
    plant: all(
      PENDING,
      // A box no layer names, open from Space on the primary button until the next key (a press step).
      (d) => appendFileSync(join(d, 'example.html'), '\n<div data-demo-row><div id="button-press-tip" popover="manual">Shown on Space</div></div>\n'),
      (d) => inDemo(d, "{ const b = root.querySelector('#button-primary'), t = root.querySelector('#button-press-tip'); b.addEventListener('keydown', (e) => (e.key === ' ' ? t.matches(':popover-open') || t.showPopover() : t.matches(':popover-open') && t.hidePopover())) }"),
    ),
    expect: each(stateRows.steps),
  },
  {
    name: 'states, once every light has read: a rule nothing reads, and a branch nothing reads beside one that is read, each fail by name',
    views: true,
    part: 'tabs',
    only: ['pressed', 'skins', 'schemes', 'phone', 'noscript'],
    states: true,
    plant: all(DEAD, DEAD_BRANCH),
    expect: each(stateRows.unread),
  },
  {
    name: 'states, with one light: a run without every light names no rule unread',
    part: 'tabs',
    only: ['noscript'],
    states: true,
    green: true,
    plant: DEAD,
    expect: each(stateRows.oneLight),
  },
]

// :checked, a state a person changes by clicking: driven by a real click, compared with a pinned row, and read as
// drawn in every view while it holds (states.mjs), in two runs: a box checked at rest and the pinned checked row,
// each drawn blank; and a box the check clicks, whose change no pinned row shows and whose click changes the stage.
// Both run on the tabs part, whose stage the drive covers in a fraction of the button's (as the run of every light
// above does).
const BOX = '[id^="tabs-tick"] { appearance: none; inline-size: 16px; block-size: 16px; margin: 0; border: 1px solid var(--ui-foreground); border-radius: 3px; background: var(--ui-background); }'
const boxes = (ids) => (d) => appendFileSync(join(d, 'example.html'), `\n<div data-demo-row>${ids.join('')}</div>\n`)
const TICK = '<input type="checkbox" id="tabs-tick" aria-label="Tick">'
const TICK_PIN = '<input type="checkbox" id="tabs-tick-pin" aria-label="Ticked" data-pin="checked">'
const TICK_ON = '<input type="checkbox" id="tabs-tick-on" aria-label="On" checked>'
/** The tabs part's skins light is off, and one of its reasons matches `re`. */
const tabsSay = (re) => (p) => {
  const l = p?.parts?.tabs?.lights?.skins
  return !!l && !l.pass && (l.fails ?? [l.detail ?? '']).some((f) => re.test(f))
}
const checkedRows = {
  blank: {
    'a box checked at rest, blank': tabsSay(/control boundary [\d.]+:1 at input#tabs-tick-on "" by/),
    'the pinned checked row, blank': tabsSay(/control boundary [\d.]+:1 at input#tabs-tick-pin "" by/),
  },
  click: {
    'a checked change no pinned row shows': tabsSay(/real checked on input#tabs-tick "": .*no pinned row shows this change/),
    'a click that leaves the stage changed': tabsSay(/real checked on input#tabs-tick "": ui-tabs-panel#tabs-main-panel-overview "[^"]*" is left with other attributes .*data-demo-seen.*must leave the stage as it found it/),
  },
}
export const CHECKED_CASES = [
  {
    name: 'a checked box drawn blank, at rest and in its pinned row, fails by name',
    part: 'tabs',
    only: ['skins'],
    states: true,
    plant: all(
      boxes([TICK_PIN, TICK_ON]),
      inCss(BOX),
      // The break: checked, every box draws in the ground's own colour, edge and fill, so nothing marks where it is.
      inCss('[id^="tabs-tick"]:checked { border-color: var(--ui-background); background: var(--ui-background); }'),
    ),
    expect: each(checkedRows.blank),
  },
  {
    name: 'a checked change no pinned row shows, and a click that leaves the stage changed, each fail by name',
    part: 'tabs',
    only: ['skins'],
    states: true,
    plant: all(
      boxes([TICK, TICK_PIN, TICK_ON]),
      inCss(BOX),
      // A change only the real click shows: no pinned row carries it.
      inCss('#tabs-tick:checked { border-width: 3px; }'),
      // The demo's change handler marks another element; the check puts back only what is checked.
      (d) => demoWith(d, "  root.querySelector('#tabs-tick').addEventListener('change', () => root.querySelector('#tabs-main-panel-overview').setAttribute('data-demo-seen', ''))"),
    ),
    expect: each(checkedRows.click),
  },
]

/** The rows every surface's run holds, each on its own read. */
export const EVERY_RUN_ROWS = { surfaces: everyRun.map(([name]) => name) }
/** The rows of each unfolded case, by run, as the runs hold them (and, for the surfaces, EVERY_RUN_ROWS in each). */
export const UNFOLDED_ROWS = {
  surfaces: Object.fromEntries(FAMILY.map((s) => [s, rowsOn(s).map(([name]) => name)])),
  states: Object.fromEntries(Object.entries(stateRows).map(([k, rows]) => [k, Object.keys(rows)])),
  checked: Object.fromEntries(Object.entries(checkedRows).map(([k, rows]) => [k, Object.keys(rows)])),
}
