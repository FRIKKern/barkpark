// Placement in a style attribute. UI SDK places a popup by writing where it sits into the box's own style
// attribute, and names the control it hangs from there too. That is the one thing a style attribute in a stage may
// hold: where a top-layer box sits, never how anything looks. The look belongs in part.css.
//
// The closed list is here, once, with the UI SDK control that writes each entry, and apart from it one more entry
// with its own reason, TRANSITION. A box is an element the census
// (layers.mjs) has seen can open in the top layer for the part: a dialog, or an element that carries popover. Every
// box property is allowed only on such a box; anchor-name only on an element whose anchor name a box's
// position-anchor names; anything else, anywhere in a stage, fails by name. docs/PARTS.md "Placement" prints the
// same list, and a unit row is red when the two differ.
//
// SLOTS is the third list, with its own reason: the pieces of a control UI SDK lays out, or sets how they take a
// press, at run time (a slider's control, track, indicator, thumbs and the range input it hides in each thumb; a number
// input's step buttons and scrub area; the sliding indicator of the tabs and of the segmented control), each with only the properties UI SDK writes on it, by line, and the values it
// writes there. A later control's pieces go in as more entries.
//
// SCROLL_LOCK is the second list, with its own reason and its values, for an element that holds a stage: the root
// element or body only, and only while a dialog box is open. OUT_OF_DOCUMENT names a stage that does not stand in
// the document; SHADOW_ABOVE names an element that holds a stage and hosts a shadow root, asked of the browser's
// own tree by layers.mjs.
//
// docs/PARTS.md "Placement" says what is read and when. placementWorld, below, keeps the log in the census's
// world and judges it. On a stage with no script, any style attribute fails: nothing there can write one.

export const REASON = 'placement is where a box sits, never how it looks'

const SELECT_MENU = 'UI SDK select and menu, on the box (foundation/platform/anchoring.js and position.js)'
/** The closed list: each property, where it may stand (`box`, or `anchor`: the element a box anchors to), and which
    UI SDK control writes it. `value`, where given, is the one value the whole shorthand may hold. */
export const PLACEMENT = [
  { property: 'anchor-name', on: 'anchor', writer: 'UI SDK select and menu, on the trigger (foundation/platform/anchoring.js)' },
  { property: 'position-anchor', on: 'box', writer: SELECT_MENU },
  { property: 'position', on: 'box', writer: SELECT_MENU },
  { property: 'top', on: 'box', writer: SELECT_MENU },
  { property: 'right', on: 'box', writer: SELECT_MENU },
  { property: 'bottom', on: 'box', writer: SELECT_MENU },
  { property: 'left', on: 'box', writer: SELECT_MENU },
  { property: 'margin-top', on: 'box', writer: SELECT_MENU },
  { property: 'margin-right', on: 'box', writer: SELECT_MENU },
  { property: 'margin-bottom', on: 'box', writer: SELECT_MENU },
  { property: 'margin-left', on: 'box', writer: SELECT_MENU },
  { property: 'position-try-fallbacks', on: 'box', writer: SELECT_MENU },
  { property: 'position-visibility', on: 'box', writer: SELECT_MENU },
  { property: '--available-height', on: 'box', writer: SELECT_MENU },
  { property: '--available-width', on: 'box', writer: SELECT_MENU },
  { property: '--anchor-width', on: 'box', writer: SELECT_MENU },
  { property: '--anchor-height', on: 'box', writer: SELECT_MENU },
  { property: '--transform-origin', on: 'box', writer: SELECT_MENU },
  { property: '--arrow-offset', on: 'box', writer: SELECT_MENU },
  { property: '--dialog-stack', on: 'box', writer: 'UI SDK dialog, on the box (components/dialog/dialog-parts.js)' },
  { property: '--keyboard-inset', on: 'box', writer: 'UI SDK dialog, on the box (foundation/platform/keyboard.js)' },
  { property: '--visual-viewport-height', on: 'box', writer: 'UI SDK dialog, on the box (foundation/platform/keyboard.js)' },
]

/** Apart from the list, with its own reason: UI SDK writes "transition: none" on a select or menu box when it first
    places it and puts the old value back in the same task (foundation/platform/position.js), so only a reader from
    the first frame sees it. Allowed only on a box, and only as "none" in all five longhands; any other value, or
    none on an element that is not a box, fails by name. */
export const TRANSITION = {
  property: 'transition',
  longhands: ['transition-behavior', 'transition-duration', 'transition-timing-function', 'transition-delay', 'transition-property'],
  value: 'none',
  on: 'box',
  reason: 'UI SDK switches motion off on a box while it measures where to put it; none takes motion away and adds no look',
  writer: 'UI SDK select and menu, on the box (foundation/platform/position.js)',
}
/** Every entry the judge allows: the list, then transition. */
export const ALLOWED = [...PLACEMENT, TRANSITION]

/** The second list, for the root element and body, which hold every stage, with its own reason: UI SDK stops the page
    scrolling behind an open dialog by writing these on the root element (its scroller), each with the one value, or
    the one kind of value, it writes; scrollbar-gutter and --scrollbar-width only when the page has a scrollbar that
    takes room. It is what UI SDK writes in the browser the check runs: where scrollbar-gutter is missing it writes
    padding-right instead, which is not here. UI SDK writes the lock a frame after the box enters the top layer and
    takes it away before the box leaves, so it is allowed only while a dialog box is open. Any other element that
    holds a stage may carry nothing: a stage inherits from it. */
export const ROOT_REASON = 'UI SDK stops the page scrolling behind an open dialog; that is behaviour, not look'
const LOCK = 'UI SDK dialog, on the root element (foundation/popups/modal.js)'
export const SCROLL_LOCK = [
  { property: 'overflow-x', on: 'root', value: 'hidden', writer: LOCK },
  { property: 'overflow-y', on: 'root', value: 'hidden', writer: LOCK },
  { property: 'scroll-behavior', on: 'root', value: 'auto', writer: LOCK },
  { property: 'scrollbar-gutter', on: 'root', value: 'stable', writer: LOCK },
  { property: '--scrollbar-width', on: 'root', length: 'px', writer: LOCK },
]

/** The third list, with its own reason, for the pieces of a UI SDK control that lays them out, or sets how they take a
    press, at run time: each slot by the element it is (`at`, a selector), and each property UI SDK writes there, by its
    lines in the writer's file, or in `file` where another file writes it. A write with `orientation` needs that value
    on the slider's `data-orientation`.
    `values` are the values UI SDK writes there (any one of them, as the browser gives it back), where `{p}` is a place
    on the track, a number from 0 to 100: UI SDK writes every place as a percentage it clamps to that range (percentOf
    in components/slider/slider-values.js), and `{px}` is a number of pixels, as JavaScript prints a number (a sign, a
    fraction, an exponent): UI SDK writes a measured box that way (layoutBox). Every entry has its values. A slot carries only its own properties; any other property there, any of them on another
    element, and a value UI SDK does not write fail by name, as any style attribute does. A later control's slots go in as more entries. */
export const SLOT_REASON = 'UI SDK lays out the pieces of a control and sets how they take a press at run time; that is where a piece sits and how it behaves, not how it looks'
const SLIDER = 'UI SDK slider, on its pieces (components/slider/slider.js)'
const PLACE = { values: ['{p}%'] }
const NUMBER = 'UI SDK number input, on its step buttons and scrub area (components/number-input/number-input.js)'
const TABS = 'UI SDK tabs, on its indicator (components/tabs/tabs.js)'
const SEGMENTED = 'UI SDK segmented control, on its indicator (components/segmented-control/segmented-control.js)'
const SIDES = ['left', 'right', 'top', 'bottom', 'width', 'height']
const PX = { values: ['{px}px'] }
export const SLOTS = [
  { slot: 'ui-slider-control', at: 'ui-slider ui-slider-control', writer: SLIDER, writes: [{ property: 'touch-action', values: ['none'], lines: [179] }] },
  { slot: 'ui-slider-track', at: 'ui-slider ui-slider-track', writer: SLIDER, writes: [{ property: 'position', values: ['relative'], lines: [187] }] },
  {
    slot: 'ui-slider-indicator',
    at: 'ui-slider ui-slider-indicator',
    writer: SLIDER,
    writes: [
      { property: 'position', values: ['absolute'], lines: [79] },
      { property: 'inset-inline-start', ...PLACE, orientation: 'horizontal', lines: [80] },
      { property: 'width', ...PLACE, orientation: 'horizontal', lines: [81] },
      { property: 'height', ...PLACE, orientation: 'vertical', lines: [81] },
      { property: 'top', values: ['0'], orientation: 'horizontal', lines: [82] },
      { property: 'bottom', values: ['0'], orientation: 'horizontal', lines: [82] },
      { property: 'bottom', ...PLACE, orientation: 'vertical', lines: [80] },
      { property: 'left', values: ['0'], orientation: 'vertical', lines: [82] },
      { property: 'right', values: ['0'], orientation: 'vertical', lines: [82] },
      { property: '--slider-indicator-start', ...PLACE, lines: [83] },
      { property: '--slider-indicator-size', ...PLACE, lines: [84] },
    ],
  },
  {
    slot: 'ui-slider-thumb',
    at: 'ui-slider ui-slider-thumb',
    writer: SLIDER,
    writes: [
      { property: 'position', values: ['absolute'], lines: [59] },
      { property: 'bottom', ...PLACE, orientation: 'vertical', lines: [60] },
      { property: 'left', values: ['50%'], orientation: 'vertical', lines: [60] },
      { property: 'translate', values: ['-50% 50%'], orientation: 'vertical', lines: [60] },
      { property: 'translate', values: ['0 -50%'], orientation: 'horizontal', lines: [65] },
      { property: 'inset-inline', values: ['calc({p}% - 50%) calc(50% - {p}%)'], orientation: 'horizontal', lines: [61] },
      { property: 'margin-inline', values: ['auto'], orientation: 'horizontal', lines: [62] },
      { property: 'justify-self', values: ['center'], orientation: 'horizontal', lines: [63] },
      { property: 'top', values: ['50%'], orientation: 'horizontal', lines: [64] },
      { property: 'z-index', values: ['1', '2'], lines: [67] },
      { property: '--slider-thumb-position', ...PLACE, lines: [68] },
    ],
  },
  {
    slot: 'the range input in ui-slider-thumb-input',
    at: 'ui-slider ui-slider-thumb > ui-slider-thumb-input > input[type="range"]',
    writer: SLIDER,
    writes: [
      { property: 'position', values: ['absolute'], lines: [88] },
      { property: 'inset', values: ['0'], lines: [89] },
      { property: 'width', values: ['100%'], lines: [90] },
      { property: 'height', values: ['100%'], lines: [91] },
      { property: 'margin', values: ['0'], lines: [92] },
      { property: 'padding', values: ['0'], lines: [93] },
      { property: 'border', values: ['0'], lines: [94] },
      { property: 'opacity', values: ['0'], lines: [95] },
      { property: 'overflow', values: ['hidden'], lines: [96] },
      { property: 'clip-path', values: ['inset(50%)'], lines: [97] },
      { property: 'white-space', values: ['nowrap'], lines: [98] },
      { property: 'pointer-events', values: ['none'], lines: [99] },
    ],
  },
  // The step buttons UI SDK binds a press and hold on (bindButton, components/number-input/number-input-api.js), with
  // the delay repeat.js gives it, 400 ms. hold.js also writes -webkit-touch-callout: none, which the browser the check
  // runs drops, so it never reaches the log and is not here. UI SDK writes on one button in each piece, the first it
  // finds (`target: (el) => el.querySelector("button")` in UI SDK's number-input.js): `first` holds the slot to
  // the element that is the first of its kind in its parent, the piece, so a second button there carries nothing.
  {
    slot: 'the first button in ui-number-input-increment or ui-number-input-decrement',
    at: 'ui-number-input ui-number-input-increment > button, ui-number-input ui-number-input-decrement > button',
    first: true,
    writer: NUMBER,
    writes: [
      { property: 'user-select', values: ['none'], lines: [71] },
      { property: '-webkit-user-select', values: ['none'], lines: [71] },
      { property: 'touch-action', values: ['manipulation'], lines: [71] },
      { property: '--hold-delay', values: ['400ms'], lines: [9], file: 'foundation/direct-manipulation/hold.js' },
    ],
  },
  {
    slot: 'ui-number-input-scrub-area',
    at: 'ui-number-input ui-number-input-scrub-area',
    writer: NUMBER,
    writes: [
      { property: 'touch-action', values: ['none'], lines: [237] },
      { property: 'user-select', values: ['none'], lines: [237] },
      { property: '-webkit-user-select', values: ['none'], lines: [237] },
    ],
  },
  // The sliding indicator of the tabs and of the segmented control: UI SDK measures the chosen item against its list
  // (layoutBox, foundation/platform/layout.js) and writes the six sides of that box on the indicator alone, each as a
  // number of pixels, `{px}`; it takes all six away when nothing is chosen.
  { slot: 'ui-tabs-indicator', at: 'ui-tabs ui-tabs-indicator', writer: TABS, writes: SIDES.map((side) => ({ property: `--active-tab-${side}`, ...PX, lines: [47] })) },
  {
    slot: 'ui-segmented-control-indicator',
    at: 'ui-segmented-control ui-segmented-control-indicator',
    writer: SEGMENTED,
    writes: SIDES.map((side) => ({ property: `--segmented-control-indicator-${side}`, ...PX, lines: [105] })),
  },
]

/** The fail for a property that is not placement, on any element in a stage. */
export const NOT_PLACEMENT = (at, prop) => `${at} was given ${prop} in a style attribute, which is not placement: the look belongs in part.css`
/** The fail for a box property on an element that cannot open in the top layer. */
export const NOT_A_BOX = (at, prop) => `${at} was given ${prop} in a style attribute, and only a box that can open in the top layer may carry it there`
/** The fail for an anchor name no box's position-anchor names. */
export const NOT_ANCHORED = (at, name) => `${at} was given anchor-name ${name} in a style attribute, and no box in the top layer anchors to it`
/** The fail for an entry with one value, given another. */
export const NOT_VALUE = (at, prop, value, entry) => `${at} was given ${prop}: ${value} in a style attribute, and ${entry.property} is allowed there only as "${entry.property}: ${entry.value}"`
/** The fail for a property off the scroll lock on the root element or body. */
export const NOT_LOCK = (at, prop) => `${at} was given ${prop} in a style attribute, and it holds every stage: only the scroll lock may stand there, while a dialog is open`
/** The fail for a scroll lock property with a value the lock does not write. */
export const LOCK_VALUE = (at, prop, value, entry) => `${at} was given ${prop}: ${value} in a style attribute, and the scroll lock writes ${prop} there only as ${entry.length ? `a ${entry.length} length` : `"${entry.value}"`}`
/** The fail for a slot's property with a value UI SDK does not write there. */
export const SLOT_VALUE = (at, prop, value, slot, w) =>
  `${at} was given ${prop}: ${value} in a style attribute, and UI SDK writes ${w.property} on ${slot} only as ${w.values.map((v) => `"${v}"`).join(' or ')}${w.values.some((v) => v.includes('{p}')) ? ', {p} a number from 0 to 100' : ''}${w.values.some((v) => v.includes('{px}')) ? ', {px} a number' : ''}`
/** The fail for a write that needs a different slider orientation. */
export const SLOT_ORIENTATION = (at, prop, value, slot, writes) =>
  `${at} was given ${prop}: ${value} in a style attribute. UI SDK writes that on ${slot} only when its slider has ${writes.map((w) => `data-orientation="${w.orientation}"`).join(' or ')}`
/** The fail for the scroll lock on the root element or body with no dialog open. */
export const NO_DIALOG = (at, prop) => `${at} was given ${prop} in a style attribute while no dialog was open: the scroll lock stands there only while a dialog is open`
/** The fail for any property on another element that holds a stage. */
export const ON_ANCESTOR = (at, prop) => `${at} was given ${prop} in a style attribute, and it holds a stage, which inherits from it: nothing may stand there`
/** The fail for a stage whose root node is not the document: one moved into a shadow root, or taken out. */
export const OUT_OF_DOCUMENT = (at) => `${at} is a stage outside the document itself: a stage stands in the document, never in a shadow root`
/** The fail for an element that holds a stage and hosts a shadow root, of any mode. */
export const SHADOW_ABOVE = (at) => `${at} hosts a shadow root above a stage: nothing that holds a stage may host one`
/** The fail for an element that holds a stage when the browser gives no answer on whether it hosts a shadow root. */
export const HOLDER_UNREAD = (at, why) => `${at} holds a stage, and the browser gave no answer on whether it hosts a shadow root (${why}): one the check cannot read fails`
/** The fail for a part whose stage's holders the check could not list for the browser. */
export const HOLDERS_UNLISTED = (part, why) => `the check could not list what holds the stage of ${part} for the browser (${why}): a holder it cannot read fails`
/** The fail for any style attribute on a stage with no script. */
export const NO_SCRIPT = (at) => `${at} carries a style attribute on the stage with no script, where nothing may write one`

/** Runs in the census's world (it is serialised): the placement log and its judge; docs/PARTS.md "Placement"
    says what is read and when. `lists` is { allowed: ALLOWED, root:
    SCROLL_LOCK, slots: SLOTS }; `script` is false on a page with no script; `say` holds the fails' wording;
    `boxes(part)` gives the elements the census has seen can open in
    the top layer for that part, and boxes() all of them; `describe(el)` names an element. Returns { watch(root): observe a document or an open
    shadow root from now on, watchDetachedParent(node): observe child-list changes before an insertion into a
    detached parent, look(part): the fails for that part, in the order first seen, holders(part): each element that
    holds a stage of the part, for the check to ask the browser whether it hosts a shadow root }. */
export function placementWorld(lists, script, say, boxes, describe) {
  const entries = new Map()
  for (const e of lists.allowed) for (const name of [e.property, ...(e.longhands ?? [])]) entries.set(name, e)
  const lock = new Map(lists.root.map((e) => [e.property, e]))
  // A scroll lock value: the one value its entry gives, or a plain length in its unit.
  const fits = (e, value) => (e.length ? new RegExp(`^\\d+(\\.\\d+)?${e.length}$`).test(value.trim()) : value.trim() === e.value)
  const pad = document.createElement('div')
  const parse = (text) => {
    pad.setAttribute('style', text)
    const decls = []
    for (let i = 0; i < pad.style.length; i++) {
      const prop = pad.style.item(i)
      decls.push({ prop, value: pad.style.getPropertyValue(prop), priority: pad.style.getPropertyPriority(prop) })
    }
    return { decls, of: (name) => pad.style.getPropertyValue(name) }
  }
  // Each slot's writes by the longhands the browser applies.
  const slots = lists.slots.map((s) => {
    const by = new Map()
    // Keep each orientation of a write. When two names give the same longhand, use the first name.
    for (const w of s.writes) for (const { prop } of parse(`${w.property}: inherit`).decls) {
      const writes = by.get(prop)
      if (!writes) by.set(prop, [w])
      else if (writes[0].property === w.property) writes.push(w)
    }
    return { ...s, by }
  })
  const sliderSlots = new Map(slots.filter((s) => s.at.startsWith('ui-slider ')).map((s) => [s.at, s]))
  const otherSlots = slots.filter((s) => !sliderSlots.has(s.at))
  // A value of a write as the browser gives it back for the longhand `prop`, on a pad of its own (parse's stays put).
  const norm = document.createElement('div')
  const given = (w, prop, v) => {
    norm.setAttribute('style', `${w.property}: ${v}`)
    return norm.style.getPropertyValue(prop).trim()
  }
  // A value fits when it is one UI SDK writes there, with {p} a place from 0 to 100. The places tried are each number in
  // the value, and the place it stands for in a form the browser folds (calc(40% - 50%) comes back as calc(-10%)).
  const slotFits = (w, prop, value) => {
    const v = value.trim()
    return w.values.some((form) => {
      // A number of pixels, as JavaScript prints one: the form with that number in it, read back alike.
      if (form.includes('{px}')) {
        const n = v.match(/^-?\d+(\.\d+)?(e[+-]?\d+)?(?=px$)/)?.[0]
        return n !== undefined && Number.isFinite(+n) && given(w, prop, form.replaceAll('{px}', n)) === v
      }
      if (!form.includes('{p}')) return given(w, prop, form) === v
      const ps = [...v.matchAll(/-?\d+(\.\d+)?/g)].flatMap((m) => [+m[0], +m[0] + 50, 50 - +m[0], -m[0], +m[0] - 50])
      return ps.some((p) => p >= 0 && p <= 100 && given(w, prop, form.replaceAll('{p}', String(p))) === v)
    })
  }
  // Whether a dialog box is open: one the census has seen can open in the top layer, open now, that is a dialog or holds
  // one. The browser tells beforetoggle at once, before a box opens or closes, so the writes waiting until then are
  // taken there, while the box is as it was.
  const DIALOG = 'dialog, [role="dialog"], [role="alertdialog"]'
  const dialogOpen = () => boxes().some((b) => b.isConnected && b.matches(':modal, :popover-open, dialog[open]') && (b.matches(DIALOG) || !!b.querySelector(DIALOG)))
  const toggles = () => take(so.takeRecords())
  const attributes = ['style', 'data-orientation', 'data-part', 'type']
  const live = {
    parent: (node) => node?.parentNode ?? null,
    children: (el) => el.children,
    attribute: (el, name) => el?.getAttribute?.(name) ?? null,
  }
  // Find the nearest marker, recorded stage and former stage owner, crossing from a shadow root to its host.
  const ancestry = (el, dom, detachedParts) => {
    let part
    let realPart = null
    let detachedPart = null
    let root = el
    for (let n = el; n; n = n instanceof ShadowRoot ? n.host : dom.parent(n)) {
      root = n
      const marker = dom.attribute(n, 'data-part')
      part ||= marker
      if (realPart === null && marker !== null && stages.get(marker)?.has(n)) realPart = marker
      if (detachedPart === null && detachedParts?.has(n)) detachedPart = detachedParts.get(n)
    }
    return { part, realPart, detachedPart, root }
  }
  const wrapperPlacement = (el, parts) => ({ parts, root: el === document.documentElement || el === document.body, dialog: dialogOpen() })
  // A wrapper's stages are its light DOM descendants at the time of the record.
  const place = (el, dom, detachedParts) => {
    const { part, realPart, detachedPart, root } = ancestry(el, dom, detachedParts)
    if (root !== document) {
      const ownerPart = realPart || detachedPart
      if (ownerPart) return { part: ownerPart }
    } else if (part) return { part }
    const parts = new Set()
    const pending = [...dom.children(el)]
    while (pending.length) {
      const child = pending.pop()
      const marker = dom.attribute(child, 'data-part')
      if (marker !== null && (root === document || stages.get(marker)?.has(child))) parts.add(marker)
      for (const next of dom.children(child)) pending.push(next)
    }
    if (!parts.size) return null
    return wrapperPlacement(el, [...parts].sort())
  }
  const sliderAt = (el, dom) => {
    // Follow DOM parents so the walk stops at a shadow root, as closest() does.
    for (let n = el; n; n = dom.parent(n)) if (n.localName === 'ui-slider') return n
    return null
  }
  const sliderSlot = (el, slider, dom, settingUpRange) => {
    if (!slider) return undefined
    if (el.localName !== 'input') return sliderSlots.get(`ui-slider ${el.localName}`)
    if (!settingUpRange && dom.attribute(el, 'type')?.toLowerCase() !== 'range') return undefined
    const wrapper = dom.parent(el)
    const thumb = dom.parent(wrapper)
    return sliderSlots.get(`ui-slider ${thumb?.localName} > ${wrapper?.localName} > input[type="range"]`)
  }
  // Every value held, by element, with its stage, slider slot and orientation.
  const held = new Map()
  const hold = (el, text, dom = live, {
    slider = sliderAt(el, dom),
    orientation = dom.attribute(slider, 'data-orientation'),
    before = null,
    settingUpRange = false,
    detachedParts,
    at = null,
  } = {}) => {
    if (text === null) return
    at ??= place(el, dom, detachedParts)
    if (at === null) return
    const slot = sliderSlot(el, slider, dom, settingUpRange)
    if (!held.has(el)) held.set(el, new Map())
    const key = JSON.stringify([at, slot?.at, orientation, text, before])
    if (!held.get(el).has(key)) held.get(el).set(key, { text, at, slot, orientation, before })
  }
  // Every stage seen, by part, including markers changed between looks.
  const stages = new Map()
  const stage = (el, part = live.attribute(el, 'data-part')) => {
    if (part === null) return
    if (!stages.has(part)) stages.set(part, new Set())
    stages.get(part).add(el)
  }
  const containsStage = (node, dom) => {
    // After replaying the removal, stages still inside this subtree reach the removed node as their root.
    for (const partStages of stages.values()) {
      for (const el of partStages) if (ancestry(el, dom).root === node) return true
    }
    return false
  }
  const named = (el) => `${el.localName}${el.id ? '#' + el.id : ''}${el.dataset?.part !== undefined ? `[data-part="${el.dataset.part}"]` : ''}`
  // UI SDK lays out a new input before setting its type. The consecutive writes from an empty style
  // qualify as setup only until the input has held its first type.
  const typedInputs = new WeakSet()
  // Keep the former stage across deliveries and synchronous flushes. Clear it when the node is added again.
  const detachedParts = new WeakMap()
  const rangeSetupWrites = (records, after) => {
    const setup = new Set()
    for (const [index, m] of records.entries()) {
      if (m.attributeName !== 'type' || m.oldValue !== null || after.get(m)?.toLowerCase() !== 'range') continue
      let first = index
      while (first > 0) {
        const write = records[first - 1]
        if (write.target !== m.target || write.attributeName !== 'style' || !after.get(write)) break
        first--
      }
      if (first === index || records[first].oldValue) continue
      for (let i = first; i < index; i++) setup.add(records[i])
    }
    return setup
  }
  const take = (records) => {
    if (!records.length) return
    const attrs = new Map(attributes.map((name) => [name, new Map()]))
    const children = new Map()
    const parents = new Map()
    const dom = {
      parent: (node) => parents.has(node) ? parents.get(node) : live.parent(node),
      children: (el) => children.get(el) ?? live.children(el),
      attribute: (el, name) => {
        const values = attrs.get(name)
        return values.has(el) ? values.get(el) : live.attribute(el, name)
      },
    }
    const after = new Map()
    // Rewind to the start of the delivery, then restore parent links and attributes in record order.
    for (let i = records.length - 1; i >= 0; i--) {
      const m = records[i]
      if (m.type === 'childList') {
        if (!children.has(m.target)) children.set(m.target, new Set(m.target.children))
        const list = children.get(m.target)
        for (const n of m.addedNodes) {
          list.delete(n)
          parents.set(n, null)
        }
        for (const n of m.removedNodes) {
          if (n.nodeType === 1) list.add(n)
          parents.set(n, m.target)
        }
      } else {
        after.set(m, dom.attribute(m.target, m.attributeName))
        attrs.get(m.attributeName).set(m.target, m.oldValue)
      }
    }
    const initialOrientations = new Map(attrs.get('data-orientation'))
    const rangeSetup = rangeSetupWrites(records, after)
    const seen = new Set()
    const turned = new Set()
    const seeStage = (el, part) => {
      stage(el, part)
      if (part === null) return
      for (let wrapper = dom.parent(el); wrapper?.nodeType === 1; wrapper = dom.parent(wrapper)) {
        const text = dom.attribute(wrapper, 'style')
        if (text !== null) hold(wrapper, text, dom, { at: wrapperPlacement(wrapper, [part]) })
      }
    }
    const arrive = (el, slider, connected) => {
      if (el.nodeType !== 1) return
      if (el.localName === 'ui-slider') slider = el
      if (el.localName === 'input' && dom.attribute(el, 'type') !== null) typedInputs.add(el)
      if (connected) seeStage(el, dom.attribute(el, 'data-part'))
      seen.add(el)
      hold(el, dom.attribute(el, 'style'), dom, { slider, detachedParts })
      for (const c of dom.children(el)) arrive(c, slider, connected)
      if (el.shadowRoot) for (const c of dom.children(el.shadowRoot)) arrive(c, null, connected)
    }
    for (const m of records) {
      if (m.type === 'childList') {
        const list = children.get(m.target)
        const { part, realPart, detachedPart, root } = ancestry(m.target, dom, detachedParts)
        const owner = root === document ? part : (realPart || detachedPart)
        for (const n of m.removedNodes) {
          list.delete(n)
          parents.set(n, null)
          if (owner) {
            detachedParts.set(n, owner)
            watchDetachedOwned(n)
          } else if (m.target instanceof DocumentFragment && detachedParts.has(n)) {
            // extractContents can move a node into its fragment before the fragment is observed.
            watchDetachedOwned(n)
          } else {
            detachedParts.delete(n)
            if (n.nodeType === 1 && containsStage(n, dom)) watchDetachedOwned(n)
          }
        }
        let addedStage = false
        for (const n of m.addedNodes) {
          if (n.nodeType === 1) {
            // Test the added subtree before linking it to its new parent in the replay.
            if (root !== document && !owner && !addedStage) addedStage = containsStage(n, dom)
            list.add(n)
          }
          parents.set(n, m.target)
          detachedParts.delete(n)
        }
        // Only connected insertions can introduce stages. Detached insertions can bring in styles already set.
        if (m.addedNodes.length && (root === document || owner)) {
          const slider = sliderAt(m.target, dom)
          for (const n of m.addedNodes) arrive(n, slider, root === document)
        } else if (addedStage) {
          for (let wrapper = m.target; wrapper?.nodeType === 1; wrapper = dom.parent(wrapper)) {
            hold(wrapper, dom.attribute(wrapper, 'style'), dom, { detachedParts })
          }
        }
        continue
      }
      const { target, attributeName: name, oldValue } = m
      const value = after.get(m)
      attrs.get(name).set(target, value)
      if (name === 'style') {
        const slider = sliderAt(target, dom)
        if (!seen.has(target) && oldValue !== null) {
          const orientation = initialOrientations.has(slider) ? initialOrientations.get(slider) : dom.attribute(slider, 'data-orientation')
          hold(target, oldValue, dom, { slider, orientation, detachedParts })
        }
        seen.add(target)
        // During a turn, UI SDK removes old declarations one at a time. Judge changed values here
        // and check every survivor once the delivery is complete.
        hold(target, value, dom, {
          slider,
          before: turned.has(slider) ? oldValue : null,
          settingUpRange: rangeSetup.has(m) && !typedInputs.has(target),
          detachedParts,
        })
      } else if (name === 'type' && target.localName === 'input' && (oldValue !== null || value !== null)) {
        typedInputs.add(target)
      } else if (name === 'data-orientation' && target.localName === 'ui-slider' && oldValue !== value) {
        turned.add(target)
      } else if (name === 'data-part' && ancestry(target, dom).root === document) {
        stage(target, oldValue)
        seeStage(target, value)
      }
    }
    for (const slider of turned) {
      for (const el of slider.querySelectorAll('[style]')) {
        if (el.closest('ui-slider') !== slider) continue
        hold(el, el.getAttribute('style'), live, { slider, detachedParts })
      }
    }
  }
  const so = new MutationObserver(take)
  const watchedRoots = new WeakSet()
  const detachedObserved = new WeakSet()
  const treeOptions = { childList: true, subtree: true, attributes: true, attributeFilter: attributes, attributeOldValue: true }
  const watchDetachedOwned = (node) => {
    if (node.nodeType !== 1 && node.nodeType !== 11) return
    if (node instanceof ShadowRoot && node.mode !== 'open') return
    if (!watchedRoots.has(node) && !detachedObserved.has(node)) {
      detachedObserved.add(node)
      so.observe(node, treeOptions)
      if (node instanceof ShadowRoot)
        for (const el of node.querySelectorAll('[style]')) hold(el, el.getAttribute('style'), live, { detachedParts })
    }
    // A subtree we already observe can acquire new shadow roots between mutations.
    if (node.shadowRoot) watchDetachedOwned(node.shadowRoot)
    for (const el of node.querySelectorAll('*')) if (el.shadowRoot) watchDetachedOwned(el.shadowRoot)
  }
  const detachedRoot = (node) => {
    for (let parent; (parent = node instanceof ShadowRoot ? node.host : node.parentNode);) node = parent
    return node
  }
  const observeDetached = (node) => {
    if (node instanceof Node && node.getRootNode() !== document) watchDetachedOwned(node)
  }
  // Put otherwise unseen moves and style writes in the same queue.
  const watchDetachedParent = (parent) => {
    if (!(parent instanceof Node) || parent.getRootNode() === document) return
    const root = detachedRoot(parent)
    observeDetached(root)
    if (parent !== root) observeDetached(parent)
  }
  const scanShadowStyles = (root, dom = live) => {
    for (const el of root.querySelectorAll('[style]')) hold(el, el.getAttribute('style'), dom)
  }
  const watch = (root) => {
    watchedRoots.add(root)
    so.observe(root, treeOptions)
    if (root === document) for (const el of root.querySelectorAll('[data-part]')) stage(el)
    if (root instanceof ShadowRoot) scanShadowStyles(root)
    root.addEventListener('beforetoggle', toggles, true)
  }
  const look = (part) => {
    take(so.takeRecords())
    for (const e of document.querySelectorAll('[style]')) hold(e, e.getAttribute('style'))
    for (const e of document.querySelectorAll('[data-part]')) stage(e)
    const mine = new Set(boxes(part))
    // The anchor names the part's boxes hang from: every position-anchor a box held, or holds from part.css.
    const anchors = new Set()
    for (const b of mine) {
      for (const { text } of held.get(b)?.values() ?? []) anchors.add(parse(text).of('position-anchor').trim())
      if (b.isConnected) anchors.add(getComputedStyle(b).getPropertyValue('position-anchor').trim())
    }
    const fails = []
    const fail = (s) => fails.includes(s) || fails.push(s)
    // A stage of the part whose root node is not the document fails: OUT_OF_DOCUMENT. (Whether anything that holds it hosts a shadow root, the check asks the browser: holders.)
    for (const s of stages.get(part) ?? []) if (s.getRootNode() !== document) fail(say.OUT_OF_DOCUMENT(named(s)))
    for (const [el, texts] of held)
      for (const { text, at, slot, orientation, before } of texts.values()) {
        if (at.part !== undefined ? at.part !== part : !at.parts.includes(part)) continue
        // An element that holds a stage is named by its tag and id: its text is every stage's.
        const who = at.part !== undefined ? describe(el) : `${el.localName}${el.id ? '#' + el.id : ''}`
        if (!script) {
          fail(say.NO_SCRIPT(who))
          continue
        }
        const previous = before === null ? null : new Map(parse(before).decls.map((d) => [d.prop, d]))
        const p = parse(text)
        for (const { prop, value, priority } of p.decls) {
          if (at.part === undefined) {
            if (!at.root) fail(say.ON_ANCESTOR(who, prop))
            else if (!lock.has(prop)) fail(say.NOT_LOCK(who, prop))
            else if (!fits(lock.get(prop), value)) fail(say.LOCK_VALUE(who, prop, value, lock.get(prop)))
            else if (!at.dialog) fail(say.NO_DIALOG(who, prop))
            continue
          }
          // A slot of a control UI SDK lays out at run time carries what UI SDK writes on it, as it writes it.
          const s = slot ?? otherSlots.find((x) => el.matches(x.at) && (!x.first || el.parentElement?.querySelector(el.localName) === el))
          const own = s?.by.get(prop)
          if (own) {
            const old = previous?.get(prop)
            if (old?.value === value && old.priority === priority && own.some((w) => w.orientation)) continue
            const here = own.filter((w) => !w.orientation || w.orientation === orientation)
            if (here.some((w) => slotFits(w, prop, value))) continue
            const other = own.find((w) => w.orientation && w.orientation !== orientation && slotFits(w, prop, value))
            if (other) fail(say.SLOT_ORIENTATION(who, prop, value, s.slot, [other]))
            else fail(say.SLOT_VALUE(who, prop, value, s.slot, here[0] ?? own[0]))
            continue
          }
          const e = entries.get(prop)
          if (!e) fail(say.NOT_PLACEMENT(who, prop))
          else if (e.on === 'box' && !mine.has(el)) fail(say.NOT_A_BOX(who, prop))
          else if (e.value !== undefined && p.of(e.property) !== e.value) fail(say.NOT_VALUE(who, prop, value, e))
          else if (e.on === 'anchor') for (const name of value.split(',').map((s) => s.trim())) if (!anchors.has(name)) fail(say.NOT_ANCHORED(who, name))
        }
      }
    return fails
  }
  // Each element that holds a stage of the part, then its name: [el, name, el, name, …].
  const holders = (part) => {
    const out = new Set()
    for (const e of document.querySelectorAll('[data-part]')) stage(e)
    for (const s of stages.get(part) ?? []) if (s.getRootNode() === document) for (let e = s.parentElement; e; e = e.parentElement) out.add(e)
    return [...out].flatMap((e) => [e, named(e)])
  }
  return { watch, watchDetachedParent, scanShadowStyles, look, holders }
}

/** placementWorld as code for the census's world, the list and the fails' wording in it: a function of
    (script, boxes, describe). `source` is probes.mjs's. */
export function placementSource(source) {
  const say = { NOT_PLACEMENT, NOT_A_BOX, NOT_ANCHORED, NOT_VALUE, SLOT_VALUE, SLOT_ORIENTATION, NO_SCRIPT, NOT_LOCK, LOCK_VALUE, NO_DIALOG, ON_ANCESTOR, OUT_OF_DOCUMENT, SHADOW_ABOVE }
  const said = `{ ${Object.entries(say).map(([k, f]) => `${k}: ${source(f)}`).join(', ')} }`
  return `((script, boxes, describe) => (${source(placementWorld)})(${JSON.stringify({ allowed: ALLOWED, root: SCROLL_LOCK, slots: SLOTS })}, script, ${said}, boxes, describe))`
}
