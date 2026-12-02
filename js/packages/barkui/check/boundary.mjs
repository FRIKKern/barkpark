// A control's boundary, whatever token draws it. installBoundary runs inside the
// check's isolated world after installHelpers (it is serialised, so it may not
// reach anything outside its own body) and adds its readers to the helper object.
// `rows` is check/highlight.mjs ROWS: how a highlighted row is read (docs/PARTS.md "Highlighted rows").
export function installBoundary(rows = { bars: [], step: Infinity, stepL: Infinity, roles: [] }) {
  const h = window.__barkCheck
  // Everything a person can operate: native controls, links, anything with a control's role or a tabindex.
  const ROLES = ['button', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'slider', 'spinbutton', 'combobox', 'textbox', 'searchbox', 'link', 'treeitem']
  const CONTROLS = `button, input:not([type="hidden"]), select, textarea, summary, a[href], [tabindex], ${ROLES.map((r) => `[role="${r}"]`).join(', ')}`
  const FIELDS = 'input, select, textarea'
  const off = (el) => !!el.closest('[data-disabled], :disabled, [aria-disabled="true"]')

  /** How faded an element is drawn over its ground: its opacity and every ancestor's up to the one that paints the ground. */
  const fadeOver = (el) => {
    let f = parseFloat(getComputedStyle(el).opacity)
    for (let n = el.parentElement; n && n.nodeType === 1; n = n.parentElement) {
      const s = getComputedStyle(n)
      if (h.rgba(s.backgroundColor)[3] >= 1) break
      if (s.display !== 'contents') f *= parseFloat(s.opacity)
    }
    return f
  }
  const insetShadows = (value) => {
    const out = []
    let depth = 0
    let cur = ''
    for (const ch of `${value},`) {
      if (ch === '(') depth++
      if (ch === ')') depth--
      if (ch === ',' && !depth) {
        if (/\binset\b/.test(cur)) out.push(...(cur.match(/(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)/g) ?? []))
        cur = ''
      } else cur += ch
    }
    return out
  }

  /** Everything that can mark where a control is, each against the ground next to it: [what, ratio]. */
  const marks = (el) => {
    const s = getComputedStyle(el)
    const ground = h.effectiveBg(el.parentElement)
    const fade = fadeOver(el)
    const against = (css) => h.against(css, ground, fade)
    const seen = [['fill', against(s.backgroundColor)]]
    const sides = ['top', 'right', 'bottom', 'left'].filter((d) => parseFloat(s.getPropertyValue(`border-${d}-width`)) > 0 && s.getPropertyValue(`border-${d}-style`) !== 'none')
    if (sides.length) seen.push(['edge', Math.min(...sides.map((d) => against(s.getPropertyValue(`border-${d}-color`))))])
    if (s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0 && !el.matches(':focus-visible')) seen.push(['outline', against(s.outlineColor)])
    for (const c of insetShadows(s.boxShadow)) seen.push(['inset ring', against(c)])
    return seen
  }
  const best = (seen) => seen.reduce((b, x) => (x[1] > b[1] ? x : b))

  /** A control at rest: its showroom pin (hover, active, focus-visible) let go while it is read, and set again after.
      Both go through restyle (probes.mjs), so the reading is the rest state, not the first frame of a change
      towards it, and the pin is back in full before the next read. */
  const atRest = (el, read) => {
    const pin = el.getAttribute('data-pin')
    if (pin === null) return read(el)
    h.restyle('a pin let go for a reading at rest', () => el.removeAttribute('data-pin'))
    try {
      return read(el)
    } finally {
      h.restyle('a pin let go for a reading at rest', () => el.setAttribute('data-pin', pin))
    }
  }

  /** The controls in a stage that a person can operate now, each as the control a person sees (probes.mjs shownAs). */
  const controls = (root) => [...new Set([...root.querySelectorAll(CONTROLS)].map(h.shownAs))].filter((el) => el.getClientRects().length && !off(el) && !h.behind?.(el))

  /** What marks where each control is: the best of its fill and its drawn edge (border, outline, inset ring),
      against the ground next to it. A control part.json calls text-only is left out only when, at rest, it
      draws no fill and no edge of its own; one that does is held to 3:1 like any other and named. A control
      whose ground cannot be read (effectiveBg gives no colour: behind an open box, with no capture there or a
      sample outside it) is read no further and is red by name, in `unread` (or, a highlighted row, in the
      highlight's fails): no comparison with that ground can hold, so none passes in silence. */
  const boundaries = (root, textOnly = []) => {
    const all = controls(root)
    const driven = boxDriven(root)
    const bare = []
    const misnamed = []
    const read = []
    const unread = []
    const highlight = { quiet: [], fails: [] }
    for (const el of all) {
      if (h.effectiveBg(el.parentElement).some(Number.isNaN)) {
        if (isRow(el)) highlight.fails.push(`the ground under the highlighted row at ${h.describe(el)} could not be read, so its highlight cannot be measured against its list`)
        else unread.push(h.describe(el))
        continue
      }
      const called = textOnly.some((sel) => el.matches(sel))
      const drawn = called ? atRest(el, (x) => marks(x).filter(([, r]) => r > 1.05)) : null
      if (called && !drawn.length) {
        bare.push(el)
        continue
      }
      const [by, ratio] = best(marks(el))
      const row = isRow(el) ? rowReading(el, [by, ratio], fadeOver(el), driven) : null
      if (row) {
        highlight.fails.push(...row.fails)
        if (row.quiet) highlight.quiet.push(row.quiet)
        if (row.read) read.push(row.read)
      } else read.push({ at: h.describe(el), by, ratio })
      if (called) misnamed.push({ at: h.describe(el), by: best(drawn)[0], ratio: best(drawn)[1] })
    }
    h.state.bare = bare
    return {
      read,
      unread,
      misnamed,
      highlight,
      bare: textOnly.map((selector) => ({ selector, controls: bare.filter((el) => el.matches(selector)).map((el) => h.describe(el)) })),
      count: all.length,
    }
  }

  // Highlighted rows (docs/PARTS.md "Highlighted rows"). A row is an option or a menu item that UI SDK marks
  // data-highlighted. Where focus stays in a text box while the keys move the highlight, the row is only the box's
  // aria-activedescendant, so the row itself must stand at 3:1: by a 2px ink bar on its leading edge. Elsewhere the
  // row has focus, base.css's ring marks it, and a quiet fill one step off its list is enough.
  const fmt = (n) => n.toFixed(2)
  const isRow = (el) => rows.roles.includes(el.getAttribute('role')) && el.hasAttribute('data-highlighted')
  const ids = (el, attr) => (el.getAttribute(attr) ?? '').split(/\s+/).filter(Boolean).map((id) => document.getElementById(id)).filter(Boolean)
  /** The row slots driven from a text box in `root` as it stands now: an input or textarea that names a list in
      aria-controls and points at a row in that list with aria-activedescendant. */
  const boxDriven = (root) => {
    const out = new Set()
    for (const box of root.querySelectorAll('input, textarea')) {
      const row = ids(box, 'aria-activedescendant')[0]
      if (row?.dataset.slot && ids(box, 'aria-controls').some((list) => list.contains(row))) out.add(row.dataset.slot)
    }
    return out
  }
  const needsBar = (el, driven) => rows.bars.includes(el.dataset.slot) || driven.has(el.dataset.slot)
  const over = (top, under) => top.slice(0, 3).map((c, i) => c * top[3] + under[i] * (1 - top[3])).concat(1)
  /** OKLCH lightness of an sRGB colour (0 to 255). */
  const okL = ([r, g, b]) => {
    const f = (v) => ((v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
    const [R, G, B] = [f(r), f(g), f(b)]
    const l = Math.cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B)
    const m = Math.cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B)
    const s = Math.cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B)
    return 0.2104542553 * l + 0.793617785 * m - 0.004072077 * s
  }
  /** The row's ink bar: its ::before, placed out of flow on the row's leading edge, at least 2px wide and the row's
      full height inside its edge. `fails` names what is missing or misplaced; `onFill` and `onGround` are its
      contrast against the row's fill and against the list's ground, at the opacity drawn. */
  const barOf = (el, fade) => {
    const at = h.describe(el)
    const ps = getComputedStyle(el, '::before')
    if (/^(none|normal)$/.test(ps.content) || ps.display === 'none' || ps.visibility === 'hidden' || ps.position !== 'absolute')
      return { fails: [`highlighted row at ${at} has no ink bar on its leading edge (its ::before, placed out of flow)`] }
    const s = getComputedStyle(el)
    const r = el.getBoundingClientRect()
    const px = (v) => parseFloat(v) || 0
    const rtl = s.direction === 'rtl'
    const start = rtl ? r.right - px(s.borderRightWidth) - px(ps.right) : r.left + px(s.borderLeftWidth) + px(ps.left)
    const tall = r.height - px(s.borderTopWidth) - px(s.borderBottomWidth)
    const fails = []
    if (!(px(ps.width) >= 2)) fails.push(`ink bar at ${at} is ${fmt(px(ps.width))}px wide, needs 2px`)
    if (Math.abs(px(ps.height) - tall) > 1) fails.push(`ink bar at ${at} is ${fmt(px(ps.height))}px tall in a row ${fmt(tall)}px tall inside its edge, needs its full height`)
    if (Math.abs(start - (rtl ? r.right : r.left)) > 1.5) fails.push(`ink bar at ${at} is not on the leading edge${rtl ? ' in RTL' : ''}: it starts ${fmt(Math.abs(start - (rtl ? r.right : r.left)))}px in from the row's ${rtl ? 'right' : 'left'}`)
    const ground = h.effectiveBg(el.parentElement)
    const fillC = h.rgba(s.backgroundColor)
    fillC[3] *= fade
    const fill = over(fillC, ground)
    const barFade = fade * parseFloat(ps.opacity)
    return { fails, onFill: h.against(ps.backgroundColor, fill, barFade), onGround: h.against(ps.backgroundColor, ground, barFade) }
  }
  /** A highlighted row's reading, given the best of its fill and edge (`best`), or null when it is read as any
      control: { read } joins the 3:1 boundary, { quiet } the highlight line, `fails` by name. Its list ground has
      been read (boundaries: a ground that cannot be read is red by name before any reading). */
  const rowReading = (el, [by, ratio], fade, driven) => {
    const at = h.describe(el)
    if (needsBar(el, driven)) {
      const b = barOf(el, fade)
      if (b.onFill === undefined) return { fails: b.fails }
      const weaker = b.onFill <= b.onGround ? ['ink bar against its row\'s fill', b.onFill] : ['ink bar against the list ground', b.onGround]
      return { fails: b.fails, read: { at, by: weaker[0], ratio: weaker[1] } }
    }
    if (ratio >= 3) return null
    const s = getComputedStyle(el)
    const ground = h.effectiveBg(el.parentElement)
    const c = h.rgba(s.backgroundColor)
    c[3] *= fade
    const step = h.against(s.backgroundColor, ground, fade)
    const dL = Math.abs(okL(over(c, ground)) - okL(ground))
    const fails = step < rows.step || dL < rows.stepL ? [`highlighted row ${fmt(step)}:1 off its list at ${at} by its fill, lightness ${dL.toFixed(3)} apart, needs ${rows.step}:1 and ${rows.stepL} lightness (one step)`] : []
    return { fails, quiet: { at, ratio: step } }
  }
  /** Whether the highlight moves anything: each highlighted row the check may let go (one not live: outside an open
      box, without focus, pointed at by no aria-activedescendant) is read with and without data-highlighted, and
      its box and every line of its text must stand where they stood, to 0.5px. Read once per surface at 1440px and
      at 390px (proofs.mjs keyFails): a skin and a scheme change no layout. */
  const moves = (root) => {
    const pointed = new Set([...document.querySelectorAll('[aria-activedescendant]')].flatMap((b) => ids(b, 'aria-activedescendant')))
    const list = [...root.querySelectorAll('[data-highlighted]')].filter((el) => isRow(el) && el.getClientRects().length && !el.closest(h.TOP) && el !== document.activeElement && !pointed.has(el))
    if (!list.length) return []
    const boxes = () =>
      list.map((el) => {
        const r = el.getBoundingClientRect()
        const lines = []
        const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT)
        for (let n = walk.nextNode(); n; n = walk.nextNode()) {
          if (!n.textContent.trim()) continue
          const range = document.createRange()
          range.selectNodeContents(n)
          for (const x of range.getClientRects()) lines.push([x.left, x.top, x.width, x.height])
        }
        return { box: [r.left, r.top, r.width, r.height], lines }
      })
    const lit = boxes()
    h.restyle('a highlight let go for a reading of its box', () => list.forEach((el) => el.removeAttribute('data-highlighted')))
    let rest
    try {
      rest = boxes()
    } finally {
      h.restyle('a highlight let go for a reading of its box', () => list.forEach((el) => el.setAttribute('data-highlighted', '')))
    }
    const NAMES = ['x', 'y', 'width', 'height']
    const fails = []
    list.forEach((el, i) => {
      const [a, b] = [lit[i], rest[i]]
      const off = (p, q) => p.findIndex((v, k) => Math.abs(v - q[k]) > 0.5)
      const k = off(a.box, b.box)
      if (k >= 0) return void fails.push(`highlighted row at ${h.describe(el)} moves when highlighted: its box ${NAMES[k]} ${fmt(b.box[k])} at rest, ${fmt(a.box[k])} highlighted`)
      if (a.lines.length !== b.lines.length) return void fails.push(`highlighted row at ${h.describe(el)} moves its text when highlighted: ${b.lines.length} line box(es) at rest, ${a.lines.length} highlighted`)
      for (let j = 0; j < a.lines.length; j++) {
        const m = off(a.lines[j], b.lines[j])
        if (m >= 0) return void fails.push(`highlighted row at ${h.describe(el)} moves its text when highlighted: text ${NAMES[m]} ${fmt(b.lines[j][m])} at rest, ${fmt(a.lines[j][m])} highlighted`)
      }
    })
    return fails
  }
  /** Each row slot that needs the bar, read right to left: the first pinned highlighted row of each is set in a
      right-to-left list for one reading, and its bar must stand on its right edge. */
  const rtlBars = (root) => {
    const driven = boxDriven(root)
    const seen = new Set()
    const fails = []
    for (const el of root.querySelectorAll('[data-highlighted]')) {
      if (!isRow(el) || off(el) || !needsBar(el, driven) || seen.has(el.dataset.slot) || !el.getClientRects().length || el.closest(h.TOP)) continue
      seen.add(el.dataset.slot)
      const list = el.parentElement
      const had = list.getAttribute('dir')
      h.restyle('a list set right to left for one reading', () => list.setAttribute('dir', 'rtl'))
      try {
        fails.push(...barOf(el, fadeOver(el)).fails.filter((f) => /leading edge/.test(f)))
      } finally {
        h.restyle('a list set right to left for one reading', () => (had === null ? list.removeAttribute('dir') : list.setAttribute('dir', had)))
      }
    }
    return { fails, read: [...seen] }
  }
  /** The keys' drive (proofs.mjs keyFails): `mark` notes the rows highlighted now; `look` names each row highlighted
      since, where focus is, and whether a text box drives it. */
  const keyMark = (root) => void (h.state.keyBefore = new Set([...root.querySelectorAll('[data-highlighted]')].filter(isRow)))
  const keyLook = (root) => {
    const focus = document.activeElement
    const before = h.state.keyBefore ?? new Set()
    const out = []
    // A row the press highlighted, or the row focus is on or points at now (a list of one keeps its highlight).
    const pointedNow = focus?.matches?.('input, textarea') ? ids(focus, 'aria-activedescendant')[0] : null
    for (const el of root.querySelectorAll('[data-highlighted]')) {
      if (!isRow(el) || off(el) || (before.has(el) && el !== focus && el !== pointedNow)) continue
      const onRow = focus === el || el.contains(focus)
      const box = focus?.matches?.('input, textarea') ? focus : null
      const driven = !!box && ids(box, 'aria-activedescendant')[0] === el && ids(box, 'aria-controls').some((list) => list.contains(el))
      out.push({ at: h.describe(el), slot: el.dataset.slot ?? '', focus: h.describe(focus), onRow, driven })
    }
    return out
  }
  /** The live text boxes of a stage, by index among its inputs and textareas: not inert, not pinned, not disabled or
      read-only, shown. */
  const liveBoxes = (root) => [...root.querySelectorAll('input, textarea')].flatMap((el, i) => (el.closest('[inert]') || el.hasAttribute('data-pin') || el.disabled || el.readOnly || !el.getClientRects().length ? [] : [i]))
  const focusBox = ([root, i]) => {
    const el = root.querySelectorAll('input, textarea')[i]
    el.focus({ preventScroll: true })
    el.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
    return h.describe(el)
  }

  Object.assign(h, { CONTROLS, FIELDS, controls, boundaries, moves, rtlBars, keyMark, keyLook, liveBoxes, focusBox, boxDriven })
}
