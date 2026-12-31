// The selftest's rows for a look read only at rest (the gate in check/probes.mjs, the door in check/capture.mjs):
// the checker's own changes start nothing, it adds no animation, every way it reads a look is gated, and a page that
// moves by its own rule is read as it truly is or is red by name as the check's own red, never read mid-way.
import { cpSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { capture, captureSentence } from './capture.mjs'
import { named, withPopover } from './layer-cases.mjs'
import { each } from './plants.mjs'
import { open } from './proofs.mjs'
import { readView, verdict } from './reading.mjs'
import * as acts from './acts.mjs'
import { launch } from './acts.mjs'

/** The button part with the named "Details" popover, `css` planted, opened with motion `motion`; `go` gets the page
    and the part, and its answer is the case's. */
export const onPage = (css, motion, go, view = {}) => onPages(1, css, motion, ([page], part) => go(page, part), view)
/** The same on `n` pages of the one browser, open at once; `go` gets the pages and the part. */
export async function onPages(n, css, motion, go, view = {}) {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-selftest-'))
  const browser = await launch({ args: ['--disable-lcd-text'] })
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    withPopover(join(dir, 'button'))
    named(join(dir, 'button'))
    const built = await buildShowroom({ dir, out: join(scratch, 'out'), proof: join(scratch, 'proof.json'), quiet: true, plantCss: css })
    const part = built.parts.find((x) => x.name === 'button')
    const pages = await Promise.all(Array.from({ length: n }, () => open({ browser, url: pathToFileURL(built.file).href, part: part.name, errors: [] }, { ...view, motion })))
    return await go(pages, part)
  } finally {
    await browser.close()
    rmSync(scratch, { recursive: true, force: true })
  }
}
/** The popover opened by its click, hidden for the capture of what is behind it and drawn again, as a reading does:
    what the read straight after each sees, or the error that refused it. `made`: animations on the page that are no
    transition or animation of a stylesheet's, so ones the checker would have made. */
async function hiddenAndBack(page) {
  await acts.clickOn(page, '#button-pop-open')
  // The click's own hover and focus changes run their course first, as they would before any reading.
  await page.waitForTimeout(100)
  const look = (on) =>
    page.barkCheck((on) => {
      const box = document.getElementById('button-pop')
      try {
        window.__barkCheck.hideLayers(on)
      } catch (e) {
        return { error: String(e.message) }
      }
      const made = document.getAnimations().filter((a) => !(a instanceof CSSTransition || a instanceof CSSAnimation)).length
      return { opacity: Number(getComputedStyle(box).opacity), running: box.getAnimations().length, made }
    }, on)
  const hidden = await look(true)
  // Frames pass while the capture is taken.
  await page.waitForTimeout(100)
  const back = await look(false)
  return { hidden, back }
}
/** The part's spinner turns for ever with motion allowed: held still, so what moves is only each row's own plant. */
const QUIET = '[data-slot="spinner"] { animation: none; }'
const NOT_AT_REST = /read on a page not at rest: .*div#button-pop /
/** Under reduced motion every property has a 0.01ms transition: hidden and drawn again, the box reads at its new
    opacity at once, in the same task; the change starts no transition and the checker adds no animation. */
const undone = () =>
  onPage('', 'reduce', async (page) => {
    const { hidden, back } = await hiddenAndBack(page)
    const held = hidden.opacity === 0 && hidden.running === 0 && hidden.made === 0 && back.opacity === 1 && back.running === 0 && back.made === 0
    if (!held) console.log(`    hidden: ${JSON.stringify(hidden)}; drawn again: ${JSON.stringify(back)}`)
    return held
  })
/** What the page does by its own rule is never undone by the checker. Held at opacity 0 by its own style, the box
    reads 0 and red. Still moving by its own rule when the checker would hide it or pin a state, the page is not at
    rest: the reading waits inside settle's bound, then is red by name; it never reads a number in between. */
const ownLook = () =>
  each({
    'a box its own style holds at opacity 0 reads at 0 when drawn again, and the reading is red at it': () =>
      onPage('#button-pop { opacity: 0; }', 'reduce', async (page, part) => {
        const { back } = await hiddenAndBack(page)
        const fails = verdict(await readView(page, part)).fails.filter((f) => f.includes('div#button-pop '))
        if (back.opacity !== 0 || !fails.length) console.log(`    drawn again: ${JSON.stringify(back)}; fails: ${JSON.stringify(fails)}`)
        return back.opacity === 0 && fails.length > 0
      }),
    'a box still fading in by its own 60 s transition is not at rest: its reading is red by name': () =>
      onPage(`${QUIET} #button-pop { transition: opacity 60s linear; } @starting-style { #button-pop:popover-open { opacity: 0; } }`, 'no-preference', async (page, part) => {
        // The click's own rest step or the reading after it: either is red by name, and no reading is taken.
        const read = await acts.clickOn(page, '#button-pop-open').then(() => readView(page, part)).then(() => 'read', (e) => String(e.message))
        const held = NOT_AT_REST.test(read)
        if (!held) console.log(`    reading: ${read.slice(0, 200)}`)
        return held
      }),
    "a control fading by its own 2 s rule when the checker pins a state reads the pinned state or is red by name, never between": () =>
      onPage(`${QUIET} #button-pop-open { transition: opacity 2s linear; } #button-pop-open[data-pin="active"] { opacity: 0.2; } #button-pop-open[data-pin="hover"] { opacity: 1; }`, 'no-preference', async (page) => {
        const got = await page.barkCheck(() => {
          const el = document.getElementById('button-pop-open')
          el.setAttribute('data-pin', 'active')
          document.getAnimations()
          try {
            window.__barkCheck.restyle('pins set or taken off', () => el.setAttribute('data-pin', 'hover'))
            return { opacity: Number(getComputedStyle(el).opacity) }
          } catch (e) {
            return { error: String(e.message) }
          }
        })
        const held = got.opacity === 1 || /read on a page not at rest: .*button#button-pop-open /.test(got.error ?? '')
        if (!held) console.log(`    pinned: ${JSON.stringify(got)}`)
        return held
      }),
  })()


/** Every way the check reads a look, called with no frame between on a page a 60 s transition of its own moves:
    each is red by name, and the count of ways is printed. `CALLS` is how each is called; a way with no call, or a
    call with no way, fails the row by name. The capture is the node-side way. */
const CALLS = {
  'window.getComputedStyle': (el) => getComputedStyle(el).opacity,
  'window.matchMedia': () => matchMedia('(min-width: 1px)').matches,
  'Element.getBoundingClientRect': (el) => el.getBoundingClientRect().width,
  'Element.getClientRects': (el) => el.getClientRects().length,
  'Element.checkVisibility': (el) => el.checkVisibility({ opacityProperty: true }),
  'Element.computedStyleMap': (el) => String(el.computedStyleMap().get('opacity')),
  'Range.getBoundingClientRect': (el) => {
    const r = document.createRange()
    r.selectNode(el)
    return r.getBoundingClientRect().width
  },
  'Range.getClientRects': (el) => {
    const r = document.createRange()
    r.selectNode(el)
    return r.getClientRects().length
  },
  'Document.elementFromPoint': () => document.elementFromPoint(1, 1),
  'Document.elementsFromPoint': () => document.elementsFromPoint(1, 1).length,
  'Document.caretPositionFromPoint': () => document.caretPositionFromPoint(1, 1),
  'Document.caretRangeFromPoint': () => document.caretRangeFromPoint(1, 1),
  // A getter's call is made from its name, so its source names the property (a call runs in the page from source).
  ...Object.fromEntries(['offsetWidth', 'offsetHeight', 'offsetTop', 'offsetLeft', 'offsetParent'].map((k) => [`HTMLElement.${k}`, new Function('el', `return el.${k}`)])),
  ...Object.fromEntries(['clientWidth', 'clientHeight', 'clientTop', 'clientLeft', 'scrollWidth', 'scrollHeight', 'scrollTop', 'scrollLeft'].map((k) => [`Element.${k}`, new Function('el', `return el.${k}`)])),
  // The probe makers read through the same ways: what they would read on a moving page is caught there too.
  'resolve (a probe on body)': () => window.__barkCheck.resolve('--ui-primary'),
  'colourVars (a probe on body)': () => window.__barkCheck.colourVars(['--ui-primary']),
}

/** A 60 s fade of the page's own on #button-primary, started by the check's world with no restyle and no frame. */
const SLOW = QUIET + ' #button-primary { transition: opacity 60s linear; } #button-primary[data-pin="hover"], #button-primary.bark-slow, #button-primary[aria-pressed="true"] { opacity: 0.5; }'
const walk = () =>
  onPage(SLOW, 'no-preference', async (page) => {
    const calls = Object.fromEntries(Object.entries(CALLS).map(([k, f]) => [k, f.toString()]))
    const got = await page.barkCheck((calls) => {
      const h = window.__barkCheck
      const el = document.getElementById('button-primary')
      el.style.opacity = '0.5'
      const out = { ways: h.looks?.ways ?? 0, gated: h.looks?.gated ?? [], reads: {} }
      for (const [k, src] of Object.entries(calls)) {
        try {
          out.reads[k] = `read ${JSON.stringify((0, eval)(`(${src})`)(el))}`.slice(0, 60)
        } catch (e) {
          out.reads[k] = String(e.message)
        }
      }
      return out
    }, calls)
    const shot = await capture(page, page.barkCheck, { x: 0, y: 0, w: 8, h: 8 }).then(() => 'read', (e) => String(e.message))
    const ways = [...got.gated.filter((k) => !(k in CALLS)).map((k) => `${k}: no call`), ...Object.keys(CALLS).filter((k) => !k.includes(' (') && !got.gated.includes(k)).map((k) => `${k}: not gated`)]
    const reds = Object.entries({ ...got.reads, 'the capture': shot }).filter(([, r]) => !RED.test(r))
    console.log(`    ways the checker reads a look: ${got.ways + 1}; gated: ${got.gated.length + (RED.test(shot) ? 1 : 0)}`)
    for (const w of ways) console.log(`    ${w}`)
    for (const [k, r] of reds) console.log(`    ${k} on a moving page: ${r}`)
    return got.ways === got.gated.length && !ways.length && !reds.length
  })
const RED = /the check could not read \(not a fault of the part\): read on a page not at rest: .*button#button-primary /

/** The reviewer's twelve ways to change a look outside restyle, each starting the page's own 60 s fade on
    #button-primary with no frame: the next read is red by name, the check's own red, never a number mid-way. */
const PLANTS = {
  'a style appended to head': () => document.head.append(Object.assign(document.createElement('style'), { textContent: '#button-primary { opacity: 0.5; }' })),
  'a style prepended to head': () => document.head.prepend(Object.assign(document.createElement('style'), { textContent: '#button-primary { opacity: 0.5 !important; }' })),
  'a style prepended to the root element': () => document.documentElement.prepend(Object.assign(document.createElement('style'), { textContent: '#button-primary { opacity: 0.5 !important; }' })),
  'style.setProperty on the element': (el) => el.style.setProperty('opacity', '0.5'),
  "setAttribute('style')": (el) => el.setAttribute('style', 'opacity: 0.5'),
  'an adopted sheet': () => {
    const s = new CSSStyleSheet()
    s.replaceSync('#button-primary { opacity: 0.5 !important; }')
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]
  },
  'insertRule into a page sheet': () => {
    const s = [...document.styleSheets].find((x) => { try { return x.cssRules } catch { return false } })
    s.insertRule('#button-primary { opacity: 0.5 !important; }', s.cssRules.length)
  },
  'classList.add': (el) => el.classList.add('bark-slow'),
  'setAttribute("data-pin")': (el) => el.setAttribute("data-pin", "hover"),
  'dataset.pin': (el) => (el.dataset.pin = 'hover'),
  "toggleAttribute('data-pin') with a value set after": (el) => {
    el.toggleAttribute('data-pin', true)
    el.setAttribute('data-pin', 'hover')
  },
  "an aria state a rule styles": (el) => el.setAttribute('aria-pressed', 'true'),
}
const plants = () =>
  each(Object.fromEntries(Object.entries(PLANTS).map(([what, plant]) => [what, () =>
    onPage(SLOW, 'no-preference', async (page) => {
      const r = await page.barkCheck(([src]) => {
        const el = document.getElementById('button-primary')
        ;(0, eval)(`(${src})`)(el)
        try {
          return `read ${getComputedStyle(el).opacity}`
        } catch (e) {
          return String(e.message)
        }
      }, [plant.toString()])
      if (!RED.test(r)) console.log(`    ${what}: ${r}`)
      return RED.test(r)
    })])))()

/** Motion declared anywhere but motion.mjs's PLACES is red by name before any light reads, and so is a shadow root
    on the page: the check reads neither. */
const OFF_LIST = {
  '::placeholder': '#button-primary::placeholder { transition: color 200ms ease-out; }',
  '::marker': '#button-primary::marker { transition: color 200ms ease-out; }',
  '::file-selector-button': '#button-primary::file-selector-button { animation: bark-spin 1s; }',
}
const UNSEEN = /the check could not read \(not a fault of the part\): motion where the check cannot see it: /
const unseen = () =>
  each({
    ...Object.fromEntries(Object.entries(OFF_LIST).map(([where, css]) => [`motion declared on ${where} is red by name`, async () => {
      const got = await onPage(css, 'reduce', async () => 'opened').catch((e) => String(e.message))
      const held = UNSEEN.test(got) && got.includes(where)
      if (!held) console.log(`    ${where}: ${got.slice(0, 200)}`)
      return held
    }])),
    'a shadow root on the page, of any mode, is red by name at the next reading': () =>
      onPage('', 'reduce', async (page, part) => {
        await page.barkCheck(() => {
          const host = Object.assign(document.createElement('div'), { id: 'bark-host' })
          document.body.append(host)
          host.attachShadow({ mode: 'closed' }).append('inside')
        })
        const read = await readView(page, part).then(() => 'read', (e) => String(e.message))
        const held = /the check could not read \(not a fault of the part\): unread: shadow root at div#bark-host/.test(read)
        if (!held) console.log(`    shadow root: ${read.slice(0, 200)}`)
        return held
      }),
  })()

/** Every motion property of the vocabulary is read under its own rule (check/motion.mjs MOTION_RULES): declared only
    at PLACES, and at its still value under reduced motion unless it sits inside a no-preference query. */
const EVERY_KIND = {
  'a scroll behavior declared on ::placeholder is red by name': ['#button-primary::placeholder { scroll-behavior: smooth; }', '::placeholder'],
  'a smooth scroll behavior under reduced motion is red by name': ['#button-primary { scroll-behavior: smooth; }', '#button-primary declares scroll-behavior: smooth outside @media (prefers-reduced-motion: no-preference)'],
  'a smooth scroll behavior only where motion is allowed reads': ['@media (prefers-reduced-motion: no-preference) { #button-primary { scroll-behavior: smooth; } }', null],
}
const everyKind = () =>
  each(Object.fromEntries(Object.entries(EVERY_KIND).map(([what, [css, said]]) => [what, async () => {
    const got = await onPage(css, 'reduce', async () => 'opened').catch((e) => String(e.message))
    const held = said ? UNSEEN.test(got) && got.includes(said) : got === 'opened'
    if (!held) console.log(`    ${what}: ${got.slice(0, 200)}`)
    return held
  }])))()

/** A scroller beside the part, holding `inside` (by default a button at its top and a far one 2000px down); `script`
    runs in the page's own world. */
const SCROLLER = '#bark-s { overflow: auto; height: 100px; }'
const FAR = '<button id="bark-near">near</button><div style="height: 2000px"></div><button id="bark-far">far</button>'
async function scroller(page, script = '', inside = FAR) {
  await page.evaluate(([s, html]) => {
    const box = Object.assign(document.createElement('div'), { id: 'bark-s' })
    box.innerHTML = html
    document.body.append(box)
    if (s) new Function(s)()
  }, [script, inside])
  await page.barkCheck(() => {
    document.getElementById('bark-s').scrollIntoView({ block: 'center', behavior: 'instant' })
    document.getElementById('bark-near')?.focus({ preventScroll: true })
  })
}
/** The far button's place before the act, in the read after it, and after the page has had 2.5 s to settle. */
async function sameAfter(page, act) {
  const top = () => page.barkCheck(() => Math.round(document.getElementById('bark-far').getBoundingClientRect().top))
  const before = await top()
  const at = await act().then(top, (e) => String(e.message))
  await new Promise((r) => setTimeout(r, 2500))
  return { before, at, settled: await top() }
}
const held = (what, got) => {
  const ok = got.at === got.settled && got.settled !== got.before
  if (!ok) console.log(`    ${what}: before ${got.before}, read at ${got.at}, at rest at ${got.settled}`)
  return ok
}

/** A key the checker presses moves focus into a scroller that scrolls smoothly: the next read is the page at rest. */
const keyAct = () =>
  each({
    'outside reduced motion, a Tab into a scroller its sheet makes smooth': () =>
      onPage(`${QUIET} ${SCROLLER} @media (prefers-reduced-motion: no-preference) { #bark-s:focus-within { scroll-behavior: smooth; } }`, 'no-preference', async (page) => {
        await scroller(page)
        return held('Tab, no-preference', await sameAfter(page, () => acts.press(page, 'Tab')))
      }),
    'under reduced motion, a Tab into a scroller the page makes smooth when focus arrives': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, "document.getElementById('bark-s').addEventListener('focusin', (e) => (e.currentTarget.style.scrollBehavior = 'smooth'))")
        return held('Tab, reduce', await sameAfter(page, () => acts.press(page, 'Tab')))
      }),
    // The focus scroll that follows the key: waited for however late it begins, and never a false red where a scroll
    // into view would move nothing.
    'a Tab whose scroll into view the page begins 30 frames later is waited for, then read at rest, on each of two pages at once': () =>
      onPages(2, SCROLLER, 'reduce', async (pages) => {
        const late = async (page, j) => {
          await scroller(page, "addEventListener('keydown', (e) => { if (e.key !== 'Tab') return; e.preventDefault(); const far = document.getElementById('bark-far'); far.focus({ preventScroll: true }); let n = 30; const go = () => (--n ? requestAnimationFrame(go) : far.scrollIntoView({ block: 'nearest' })); requestAnimationFrame(go) }, { once: true })")
          return held(`Tab, late, page ${j + 1}`, await sameAfter(page, () => acts.press(page, 'Tab')))
        }
        return (await Promise.all(pages.map(late))).every(Boolean)
      }),
    'a Tab to an element larger than its scroller\'s view reads at rest once it covers the view, not red': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, '', '<button id="bark-near">near</button><div style="height: 2000px"></div><div id="bark-far" tabindex="0" style="height: 300px">tall</div>')
        return held('Tab, larger than the view', await sameAfter(page, () => acts.press(page, 'Tab')))
      }),
    'a Tab to an element its scroller is at its limit to bring further in reads at once, not red': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, '', '<button id="bark-near">near</button><button id="bark-far" style="position: relative; top: -80px">up</button><div style="height: 2000px"></div>')
        const got = await sameAfter(page, () => acts.press(page, 'Tab'))
        const ok = got.before === got.at && got.at === got.settled
        if (!ok) console.log(`    Tab, at the limit: before ${got.before}, read at ${got.at}, at rest at ${got.settled}`)
        return ok
      }),
    'a key with nothing focused reads at once, not red': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page)
        await page.barkCheck(() => document.activeElement?.blur())
        const got = await acts.press(page, 'Shift').then(() => 'read on', (e) => String(e.message))
        if (got !== 'read on') console.log(`    nothing focused: ${got.slice(0, 200)}`)
        return got === 'read on'
      }),
    'a Tab that moves focus out of view, where no scroll brings it in, is red there, naming the key and the element': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, "addEventListener('keydown', (e) => { if (e.key !== 'Tab') return; e.preventDefault(); document.getElementById('bark-far').focus({ preventScroll: true }) }, { once: true })")
        const got = await acts.press(page, 'Tab').then(() => 'read on', (e) => String(e.message))
        const ok = /the check could not read \(not a fault of the part; task-937d3e772d576b90\): focus outside the view after a key: after the key Tab at check\/rest-cases\.mjs:\d+, button#bark-far "far" has focus outside the view of div#bark-s/.test(got)
        if (!ok) console.log(`    focus out of view: ${got.slice(0, 200)}`)
        return ok
      }),
    'a Tab after which the page keeps scrolling past the bound is red there, naming the act and where it was made': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, "addEventListener('keydown', () => { const box = document.getElementById('bark-s'); const go = () => { box.scrollTop = (box.scrollTop + 7) % 1900; requestAnimationFrame(go) }; go() }, { once: true })")
        const got = await acts.press(page, 'Tab').then(() => 'read on', (e) => String(e.message))
        const ok = /read on a page not at rest: the key Tab at check\/rest-cases\.mjs:\d+: a scroll under way at [^:]*div#bark-s/.test(got)
        if (!ok) console.log(`    past the bound: ${got.slice(0, 200)}`)
        return ok
      }),
  })()

/** A page that moves itself on every frame by a script of its own, with no transition or animation in it: a frame
    loop writing a style on a control, a frame loop writing a rule through a sheet of the page's own, and a frame loop
    writing a scroller's position. Each is started in the page's own world; the next reading waits inside the bound
    for a frame across which the page reads the same, finds none, and is red by name, naming the read and what
    changed. No capture is taken from the page, and a hit test after it is red by name the same way. Each loop with
    what the gate says changed. */
const LOOPS = {
  'a frame loop writing a style': [
    'const el = document.getElementById("button-primary"); let n = 0; const go = () => { el.style.translate = `${++n % 9}px 0`; requestAnimationFrame(go) }; requestAnimationFrame(go)',
    'the page changed across one frame: the style attribute of button#button-primary ',
  ],
  'a rule written through the sheet': [
    'const s = document.head.appendChild(Object.assign(document.createElement("style"), { id: "bark-loop" })).sheet; s.insertRule("#button-primary {}"); let n = 0; const go = () => { s.cssRules[0].style.translate = `${++n % 9}px 0`; requestAnimationFrame(go) }; requestAnimationFrame(go)',
    'the page changed across one frame: a rule of the sheet <style#bark-loop>: #button-primary',
  ],
  'a frame loop writing a scroll position': [
    'const box = document.getElementById("bark-s"); const go = () => { box.scrollTop = (box.scrollTop + 7) % 1900; requestAnimationFrame(go) }; requestAnimationFrame(go)',
    'a scroll under way at ',
  ],
}
/** The check's own red for `read` on a page not at rest, saying `said`. */
const notSteady = (read, said) => (got) => got.includes(`the check could not read (not a fault of the part): read on a page not at rest: ${read}: ${said}`)
/** How many captures this process has taken (capture.mjs's line). */
const captures = () => Number(/^capture: (\d+) captures/.exec(captureSentence())[1])
const loops = () =>
  each(Object.fromEntries(['reduce', 'no-preference'].map((motion) => [`each loop, ${motion}`, () =>
    // One page for each loop, open at once in one browser, each read at the same time.
    onPages(Object.keys(LOOPS).length, motion === 'reduce' ? SCROLLER : `${QUIET} ${SCROLLER}`, motion, async (pages, part) => {
      const loops = Object.entries(LOOPS)
      for (const [i, [, [script]]] of loops.entries()) {
        await scroller(pages[i])
        await pages[i].evaluate((s) => new Function(s)(), script)
      }
      // The loops run some frames before the readings start.
      await pages[0].waitForTimeout(100)
      const before = captures()
      const reads = await Promise.all(pages.map((page) => readView(page, part).then(() => 'read', (e) => String(e.message))))
      const taken = captures() - before
      // A hit test, after the reading, in the check's world.
      const hits = await Promise.all(pages.map((page) => page.barkCheck(() => {
        try {
          return `hit ${window.__barkCheck.describe(document.elementFromPoint(1, 1))}`
        } catch (e) {
          return String(e.message)
        }
      })))
      let held = !taken
      if (taken) console.log(`    ${motion}: ${taken} capture(s) taken from a page that moves`)
      for (const [i, [what, [, said]]] of loops.entries()) {
        const red = notSteady('a reading', said)(reads[i]) && notSteady('Document.elementFromPoint', said)(hits[i])
        if (!red) console.log(`    ${what}, ${motion}: reading: ${reads[i].slice(0, 200)}; hit test: ${hits[i].slice(0, 200)}`)
        held &&= red
      }
      return held
    })])))()

/** After a key, the page writes an attribute of its own by script, with no transition or animation in it, as a
    menu's exit writes data-ending-style, waits on a timer and takes it off frames later: the wait after the act waits
    for a frame across which nothing changes, and its own look at where focus stands is no read of a page in change.
    Changes in bursts of three frames, a frame with no change after each, ten times, are read at a frame with no
    change, never red mid-way; one set and taken off inside each frame is no change and reads at once; one on every
    frame is red past the bound, naming the key and what changed. Each with its script, run in the page's own world on
    the Tab, and what the act must give. (Every call into the check's world first waits for rest, guard.mjs, so a
    change that ends after its first quiet frame is over before the act's own wait begins: the bursts outlast that.) */
const WRITES = {
  'changes in bursts, a frame with no change after each': [
    "const box = document.getElementById('bark-s'); box.setAttribute('data-bark-x', '0'); let n = 0; const go = () => { n++; if (n > 40) return box.removeAttribute('data-bark-x'); if (n % 4) box.setAttribute('data-bark-x', String(n)); requestAnimationFrame(go) }; requestAnimationFrame(go)",
    (got) => got === 'read on',
  ],
  'a change set and taken off inside every frame': [
    "const box = document.getElementById('bark-s'); const go = () => { box.setAttribute('data-bark-x', '1'); box.removeAttribute('data-bark-x'); requestAnimationFrame(go) }; requestAnimationFrame(go)",
    (got) => got === 'read on',
  ],
  'a change on every frame': [
    "const box = document.getElementById('bark-s'); let n = 0; const go = () => { box.setAttribute('data-bark-x', String(++n)); requestAnimationFrame(go) }; requestAnimationFrame(go)",
    (got) => /read on a page not at rest: the key Tab at check\/rest-cases\.mjs:\d+: the page changed across one frame: the data-bark-x attribute of div#bark-s /.test(got),
  ],
}
const writesAfterKey = () =>
  onPages(Object.keys(WRITES).length, SCROLLER, 'reduce', async (pages) => {
    const rows = Object.entries(WRITES)
    const got = await Promise.all(rows.map(async ([, [script, holds]], i) => {
      const page = pages[i]
      // The Tab keeps focus where it is, in view, so the act's own look at focus runs on every frame it waits.
      await scroller(page, `addEventListener('keydown', (e) => { if (e.key !== 'Tab') return; e.preventDefault(); ${script} }, { once: true })`)
      const said = await acts.press(page, 'Tab').then(() => 'read on', (e) => String(e.message))
      return [said, holds(said)]
    }))
    let held = true
    for (const [i, [what]] of rows.entries()) {
      const [said, ok] = got[i]
      if (!ok) console.log(`    ${what}: ${said.slice(0, 300)}`)
      held &&= ok
    }
    return held
  })

/** What the check reads about motion holds in every state the checker puts a page in: a rule that matches only in
    one state is read as any other, and after an act the page is at rest by what it does then. */
const HALF = '<div style="height: 80px"></div><button id="bark-far" style="height: 40px">half</button><div style="height: 2000px"></div>'
/** A click on the part of a control its scroller shows, the control half inside the scroller's view: the browser
    does not scroll a click's focus, so nothing moves and nothing is red. */
const halfClick = (what, css, motion) =>
  onPage(css, motion, async (page) => {
    await scroller(page, '', HALF)
    const r = await page.barkCheck(() => document.getElementById('bark-far').getBoundingClientRect().toJSON())
    const got = await sameAfter(page, () => acts.click(page, r.x + r.width / 2, r.y + 10))
    const ok = got.before === got.at && got.at === got.settled
    if (!ok) console.log(`    ${what}: before ${got.before}, read at ${got.at}, at rest at ${got.settled}`)
    return ok
  })
const everyState = () =>
  each({
    'outside reduced motion, a click onto a control half inside its scroller reads at once, not red': () =>
      halfClick('click, half inside, no-preference', `${QUIET} ${SCROLLER} @media (prefers-reduced-motion: no-preference) { #bark-s { scroll-behavior: smooth; } }`, 'no-preference'),
    'under reduced motion, a click onto a control half inside its scroller reads at once, not red': () => halfClick('click, half inside, reduce', SCROLLER, 'reduce'),
    'under reduced motion, a smooth scroll declared for one state only is red by name at open': async () => {
      const got = await onPage(`${SCROLLER} #bark-s:focus-within { scroll-behavior: smooth; }`, 'reduce', async () => 'opened').catch((e) => String(e.message))
      const ok = UNSEEN.test(got) && got.includes('#bark-s:focus-within declares scroll-behavior: smooth')
      if (!ok) console.log(`    one state, reduce: ${got.slice(0, 200)}`)
      return ok
    },
    'outside reduced motion, the pointer over a scroller that scrolls itself smoothly on hover': () =>
      onPage(`${QUIET} ${SCROLLER} @media (prefers-reduced-motion: no-preference) { #bark-s:hover { scroll-behavior: smooth; } }`, 'no-preference', async (page) => {
        await scroller(page, "document.getElementById('bark-s').addEventListener('mouseenter', (e) => e.currentTarget.scrollTo({ top: 2000 }))")
        const r = await page.barkCheck(() => document.getElementById('bark-s').getBoundingClientRect().toJSON())
        return held('hover, no-preference', await sameAfter(page, () => acts.pointTo(page, r.x + 10, r.y + 10)))
      }),
    'under reduced motion, the pointer over a scroller the page makes smooth on hover': () =>
      onPage(SCROLLER, 'reduce', async (page) => {
        await scroller(page, "document.getElementById('bark-s').addEventListener('mouseenter', (e) => { e.currentTarget.style.scrollBehavior = 'smooth'; e.currentTarget.scrollTo({ top: 2000 }) })")
        const r = await page.barkCheck(() => document.getElementById('bark-s').getBoundingClientRect().toJSON())
        return held('hover, reduce', await sameAfter(page, () => acts.pointTo(page, r.x + 10, r.y + 10)))
      }),
  })()

/** The checker's skin switch goes through restyle: a read straight after it reads the new skin on a sound page; on a
    page still moving by its own rule, the switch waits inside the bound, then is red by name, never a silent read. */
const skinSwitch = () =>
  each({
    'on a sound page, a read straight after the switch reads at rest': () =>
      onPage(QUIET, 'no-preference', async (page) => {
        const skins = ['ember', 'fjord']
        const seen = []
        for (const k of skins) {
          await page.barkCheck((k) => window.__barkCheck.restyle('a skin and scheme set', () => document.documentElement.setAttribute('data-skin', k)), k)
          seen.push(await page.barkCheck(() => {
            const el = document.getElementById('button-primary')
            try {
              return { colour: getComputedStyle(el).backgroundColor, moving: window.__barkCheck.moving().length }
            } catch (e) {
              return { error: String(e.message) }
            }
          }))
        }
        const held = seen.every((s) => s.colour && s.moving === 0) && seen[0].colour !== seen[1].colour
        if (!held) console.log(`    sound: ${JSON.stringify(seen)}`)
        return held
      }),
    'on a page moving by its own 60 s rule, the switch is red by name': () =>
      onPage(`${QUIET} #button-primary { transition: opacity 60s linear; }`, 'no-preference', async (page) => {
        await page.barkCheck(() => (document.getElementById('button-primary').style.opacity = '0.5'))
        const got = await page.barkCheck(() => window.__barkCheck.restyle('a skin and scheme set', () => document.documentElement.setAttribute('data-skin', 'fjord'))).then(() => 'switched', (e) => String(e.message))
        const held = /the check could not read \(not a fault of the part\): read on a page not at rest: the checker's change "a skin and scheme set": button#button-primary /.test(got)
        if (!held) console.log(`    moving: ${got.slice(0, 200)}`)
        return held
      }),
  })()

/** A capture during which the page moves, as a full-page capture can: the page is back at the scroll it had before,
    and a read straight after finds it at rest. The page's title is fixed to the view, in the clip's corner. The
    capture is handed a page whose screenshot scrolls the page first, on its first shot alone or on every shot: with
    the fixed box in the clip, a shot taken while the page moved is never read; the capture is taken again, and a
    page that moves during every shot is red by name as the check's own red. With no such box in the clip (a clip at
    the page's foot), the shot is read as taken. */
const MOVED = /the check could not read \(not a fault of the part\): the page moved during the capture \d+ times, from scroll /
const PINNED = '.sr-top h1 { position: fixed; top: 0; left: 0; margin: 0 }'
const captureMoves = () =>
  onPage(PINNED, 'reduce', async (page) => {
    const where = () => page.barkCheck(() => ({ x: scrollX, y: scrollY, most: document.documentElement.scrollHeight - innerHeight, h: innerHeight }))
    const before = await where()
    if (before.most < 100) {
      console.log(`    the page scrolls ${before.most}px, too little for a capture to move it`)
      return false
    }
    const wrong = Buffer.from('a shot taken while the page moved')
    const moving = (moves) => {
      let n = 0
      return {
        shots: () => n,
        screenshot: async (o) => {
          if (++n > moves) return page.screenshot(o)
          await page.barkCheck((top) => scrollTo({ left: 0, top, behavior: 'instant' }), before.most)
          return wrong
        },
      }
    }
    const take = async (moves, y) => {
      const fake = moving(moves)
      const shot = await capture(fake, page.barkCheck, { x: 0, y, w: 8, h: 8 }).then(
        (png) => (png === wrong.toString('base64') ? 'read the shot taken while the page moved' : 'read'),
        (e) => String(e.message),
      )
      const after = await where()
      const rest = await page.barkCheck((_, mark) => window.__barkCheck.still('the read after a capture', mark).then(() => 'at rest', (e) => String(e.message)))
      const what = `${moves === 1 ? 'the first shot' : 'every shot'}, ${y ? 'no' : 'the'} fixed box in the clip`
      console.log(`    the page moved to ${before.most}px during ${what}: ${fake.shots()} shots; the capture ${shot.slice(0, 200)}; the page at ${after.y}px after it, ${before.y}px before; the read straight after ${rest}`)
      return { shot, shots: fake.shots(), sound: after.x === before.x && after.y === before.y && rest === 'at rest' }
    }
    const once = await take(1, 0)
    const always = await take(Infinity, 0)
    // The page's last pixels: no box fixed to the view is there while the page is at its top.
    const free = await take(1, before.most + before.h - 8)
    return once.shot === 'read' && once.shots === 2 && MOVED.test(always.shot) && free.shot === 'read the shot taken while the page moved' && free.shots === 1 && [once, always, free].every((t) => t.sound)
  })

/** A capture whose clip lies inside the view, at 1440px and at 390px as a phone shows it. On a page that moves under
    a full-page capture, as Chromium's does at some scroll spots at phone width (its screenshot scrolls the page to
    its foot whenever it is asked for the full page; a shot of the view moves nothing), the page's scroll is read
    before the capture, straight after each shot and after it: the title is fixed to the view in the clip's corner,
    so a moved shot is taken again and, every time, red by name. Then, on a page that stays, a clip near the top
    and one near the foot of the view each read byte for byte what a full-page shot of the clip draws, on the page
    and on the reference tab, which the phone shows zoomed out. The desktop page also checks fractional clip
    dimensions after its first full-page shot. */
const PHONE = { width: 390, height: 844, mobile: true, scale: 2 }
const captureInView = async () => {
  let held = await captureClipEdges()
  for (const view of [{}, PHONE]) {
    const at = view.width ? '390px' : '1440px'
    held = (await onPage(PINNED, 'reduce', async (page) => {
      const where = () => page.barkCheck(() => ({ x: scrollX, y: scrollY, most: document.documentElement.scrollHeight - innerHeight }))
      const { most } = await where()
      await page.barkCheck((top, mark) => (scrollTo({ left: 0, top, behavior: 'instant' }), window.__barkCheck.still('the page scrolled for the row', mark)), Math.round(most / 2))
      // The reference tab, given lines of words, scrolled too.
      await page.barkRef.world(() => document.body.replaceChildren(...Array.from({ length: 160 }, (_, i) => Object.assign(document.createElement('p'), { textContent: `Line ${i}: the quick brown fox ${'jumps '.repeat(i % 7)}over` }))))
      await page.barkRef.world((_, mark) => (scrollTo({ left: 0, top: 900, behavior: 'instant' }), window.__barkCheck.still('the reference tab scrolled for the row', mark)))
      // The first capture of each tab is a full-page one; the clips are read after it.
      let same = true
      for (const [tab, world, ref] of [['page', page.barkCheck, page], ['reference tab', page.barkRef.world, page.barkRef.page]]) {
        const v = await world(() => ({ x: visualViewport.pageLeft, y: visualViewport.pageTop, w: visualViewport.width, h: visualViewport.height, zoom: visualViewport.scale }))
        for (const [edge, y] of [['top', v.y + 60.5], ['foot', v.y + v.h - 100.25]]) {
          const clip = { x: v.x + 8, y, w: Math.min(300, v.w - 16), h: 40 }
          const png = await capture(ref, world, clip)
          const full = (await ref.screenshot({ clip: { x: clip.x, y: clip.y, width: clip.w, height: clip.h }, fullPage: true, scale: 'device', caret: 'initial' })).toString('base64')
          await world(([l, t], mark) => (scrollTo({ left: l, top: t, behavior: 'instant' }), window.__barkCheck.still('the row put the page back', mark)), [v.x, v.y])
          if (png !== full) console.log(`    ${at}, ${tab} at zoom ${v.zoom}: the clip near the ${edge} of the view does not read what a full-page shot draws`)
          same &&= png === full
        }
      }
      const before = await where()
      const during = []
      const fake = {
        screenshot: async (o) => {
          if (o.fullPage) await page.barkCheck((top) => scrollTo({ left: 0, top, behavior: 'instant' }), most)
          during.push(await where())
          return page.screenshot(o)
        },
      }
      const shot = await capture(fake, page.barkCheck, { x: 0, y: before.y, w: 8, h: 8 }).then(() => 'read', (e) => String(e.message))
      const after = await where()
      console.log(`    ${at}: a clip inside the view, the page at ${before.y}px of ${most}px before the capture: ${during.length} shot(s), the page at ${during.map((w) => `${w.y}px`).join(', ')} straight after each, ${after.y}px after it; the capture ${shot.slice(0, 200)}`)
      const kept = most >= 100 && shot === 'read' && during.length > 0 && [...during, after].every((w) => w.x === before.x && w.y === before.y)
      const fractional = view === PHONE || await captureFractionalClip(page, before)
      return kept && same && fractional
    }, view)) && held
  }
  return held
}

async function captureFractionalClip(page, before) {
  const world = page.barkCheck
  let held = true
  // Playwright and Chromium round a size just below a whole pixel differently.
  for (const [side, w, h] of [['width', 40.9995, 40], ['height', 40, 40.9995]]) {
    const clip = { x: before.x + 8, y: before.y + 60, w, h }
    let view = false
    const watched = {
      screenshot: (o) => {
        view ||= !o.fullPage
        return page.screenshot(o)
      },
    }
    const png = await capture(watched, world, clip).catch((e) => {
      if (!/^the check could not read \(not a fault of the part\): /.test(e.message)) throw e
      return null
    })
    const full = { clip: { x: clip.x, y: clip.y, width: w, height: h }, fullPage: true, scale: 'device', caret: 'initial' }
    const same = png === null || png === (await page.screenshot(full)).toString('base64')
    if (view || !same) {
      console.log(`    a clip with a fractional ${side} ${view ? 'used the view' : 'used the full page'}${same ? '' : ' and differed from the full-page shot'}`)
      held = false
    }
  }
  console.log(`    ${held ? 'pass' : 'FAIL'} a clip with a fractional width or height uses the full page or is refused by name`)
  return held
}

async function captureClipEdges() {
  const browser = await launch()
  try {
    const page = await browser.newPage({ viewport: { width: 320, height: 200 } })
    await page.setContent(`<!doctype html><style>
      body { margin: 0; width: 500px; height: 500px; background: #ddd; }
      #fixed { position: fixed; left: 16px; top: 155px; width: 12px; height: 24px; background: #000; }
    </style><div id="fixed"></div>`)
    // This page is already at rest. It has no popovers or dialogs.
    await page.evaluate(() => {
      window.__barkCheck = { still: () => {}, describe: (el) => el.id, TOP: ':popover-open' }
    })
    const world = (read, arg) => page.evaluate(read, arg)
    let held = true
    for (const [name, check] of [
      ['a capture with less than one CSS pixel inside the page is refused before a shot', captureAtPageEdge],
      ['a capture with NaN or infinity in its clip is refused before a shot', captureWithNonFiniteClip],
      ['a capture starting at a fractional pixel with a fixed box and reaching past the view uses the full page', captureWithFractionalStart],
    ]) {
      const pass = await check(page, world)
      console.log(`    ${pass ? 'pass' : 'FAIL'} ${name}`)
      held &&= pass
    }
    return held
  } finally {
    await browser.close()
  }
}

async function captureRefusals(page, world, cases) {
  let held = true
  for (const [clip, reason] of cases) {
    let shots = 0
    const watched = {
      screenshot: (options) => {
        shots++
        return page.screenshot(options)
      },
    }
    const got = await capture(watched, world, clip).then((png) => {
      const bytes = Buffer.from(png, 'base64')
      return `the shot was ${bytes.readUInt32BE(16)} by ${bytes.readUInt32BE(20)} pixels`
    }, (e) => e.message)
    const pass = shots === 0 && got === `the check could not read (not a fault of the part): ${reason}`
    if (!pass) console.log(`    the check took ${shots} ${shots === 1 ? 'shot' : 'shots'} for ${clip.w} by ${clip.h} at ${clip.x}, ${clip.y}. ${got.split('\n')[0]}`)
    held &&= pass
  }
  return held
}

const captureAtPageEdge = (page, world) => captureRefusals(page, world, [
  [{ x: 499.75, y: 20, w: 1.5, h: 40 }, 0.25, 40],
  [{ x: 20, y: 499.75, w: 40, h: 1.5 }, 40, 0.25],
  [{ x: -1.25, y: 20, w: 1.5, h: 40 }, 0.25, 40],
  [{ x: 20, y: -1.25, w: 40, h: 1.5 }, 40, 0.25],
  [{ x: 501, y: 20, w: 1.5, h: 40 }, 0, 40],
].map(([clip, w, h]) => [clip, `the capture is ${w} by ${h} CSS pixels inside the page. Each side must be at least one CSS pixel`]))

const captureWithNonFiniteClip = (page, world) => captureRefusals(page, world, [
  ['x', 'left edge'], ['y', 'top edge'], ['w', 'width'], ['h', 'height'],
].flatMap(([key, name]) => [NaN, Infinity, -Infinity].map((value) => [
  { x: 20, y: 20, w: 40, h: 40, [key]: value },
  `the capture's ${name} is ${value}. It must be a finite number`,
])))

async function captureWithFractionalStart(page, world) {
  await capture(page, world, { x: 0, y: 0, w: 8, h: 8 })
  const clip = { x: 8, y: 150.5, w: 40, h: 80 }
  const shots = []
  const watched = {
    screenshot: (options) => {
      shots.push(options)
      return page.screenshot(options)
    },
  }
  const png = await capture(watched, world, clip)
  const full = await page.screenshot({ clip: { x: clip.x, y: clip.y, width: clip.w, height: clip.h }, fullPage: true, scale: 'device', caret: 'initial' })
  const pass = shots.length === 1 && shots[0].fullPage && png === full.toString('base64')
  if (!pass) console.log(`    the capture took ${shots.map((s) => `${s.clip.width} by ${s.clip.height} ${s.fullPage ? 'on the full page' : 'in the view'}`).join(', ')}`)
  return pass
}

/** A shot of the view on a page that moves after the view is read and before the shot, with no box placed against
    the view in the clip (the index's list, the page's one sticky box, is planted static): the page is put back, and
    the shot is taken again; on a move before every shot the capture is red by name as the check's own. */
const captureViewMoves = () =>
  onPage('.sr-index ul { position: static }', 'reduce', async (page) => {
    const where = () => page.barkCheck(() => ({ x: scrollX, y: scrollY, most: document.documentElement.scrollHeight - innerHeight, h: innerHeight }))
    const { most, h } = await where()
    await page.barkCheck((top, mark) => (scrollTo({ left: 0, top, behavior: 'instant' }), window.__barkCheck.still('the page scrolled for the row', mark)), Math.round(most / 2))
    const before = await where()
    const clip = { x: 8, y: before.y + Math.round(h / 2), w: 8, h: 8 }
    await capture(page, page.barkCheck, clip) // a page's first shot is a full-page one
    const take = async (moves) => {
      let [n, views] = [0, 0]
      const fake = { screenshot: async (o) => {
        views += o.fullPage ? 0 : 1
        if (++n <= moves) await page.barkCheck((top) => scrollTo({ left: 0, top, behavior: 'instant' }), before.y + 40)
        return page.screenshot(o)
      } }
      const shot = await capture(fake, page.barkCheck, clip).then(() => 'read', (e) => String(e.message))
      const after = await where()
      console.log(`    the page moved 40px before ${moves === 1 ? 'the first shot' : 'every shot'}, no fixed box in the clip: ${n} shot(s), ${views} of the view; the capture ${shot.slice(0, 200)}; the page at ${after.y}px after it, ${before.y}px before`)
      return { shot, n, sound: views === n && after.x === before.x && after.y === before.y }
    }
    const [once, always] = [await take(1), await take(Infinity)]
    return most >= 100 && once.shot === 'read' && once.n === 2 && MOVED.test(always.shot) && always.n === 3 && once.sound && always.sound
  })

/** A stage that moves when the page's first full-page shot lays the page out again, as Playwright's does (it drops a
    phone's coarse pointer, and text in the showroom's header can take another height): the page is handed a
    screenshot that, on its first full-page shot, sets a mark on the page's root under which the stage stands 21px
    lower. Every shot after that one is taken where the stage stands after it, and the reading reads. */
const MOVES = 'html[data-laid-out-again] body { padding-top: 21px }'
const firstShotMoves = () =>
  onPage(MOVES, 'reduce', async (page, part) => {
    const top = () => page.barkCheck(() => Math.floor(document.querySelector('[data-part="button"]').getBoundingClientRect().top + scrollY))
    const before = await top()
    const shots = []
    let laid = false
    const fake = {
      ...Object.fromEntries(['barkCdp', 'barkCensus', 'barkCheck', 'barkCover', 'barkRef', 'barkScale'].map((k) => [k, page[k]])),
      screenshot: async (o) => {
        // Where the stage stands as the shot is taken: the capture has found the page at rest.
        const at = await top()
        if (o.fullPage && !laid) {
          laid = true
          await page.barkCheck(() => window.__barkCheck.restyle('pins set or taken off', () => document.documentElement.setAttribute('data-laid-out-again', '')))
        }
        const png = await page.screenshot(o)
        const y = o.fullPage ? o.clip.y : o.clip.y + (await page.barkCheck(() => visualViewport.pageTop))
        shots.push({ y, top: at })
        return png
      },
    }
    const read = await readView(fake, part).then(() => 'read', (e) => String(e.message))
    const after = await top()
    const wrong = shots.slice(1).filter((s) => s.y !== s.top)
    console.log(`    the stage stood at ${before}px, ${after}px after the first full-page shot; ${shots.length} shot(s), at ${shots.map((s) => `${s.y}px (stage ${s.top}px)`).join(', ')}; the reading ${read.slice(0, 200)}`)
    return after === before + 21 && read === 'read' && shots.length > 1 && !wrong.length
  })

/** A stage taller than a phone's view with a box open in the top layer, placed against the view, in its clip: the
    trigger menu's list, the combobox's and the autocomplete's at 390px. Chromium's full-page shot at phone width moves
    the page from most scroll spots (by 1px to 100px and more, with focus in a text box or not), the same way from the
    same spot every time, and a capture during which the page moved with such a box in the clip is taken again, so
    every try moved and the capture was red by name. The button's stage is planted 1200px taller, with a blue band
    along its top and a green one along its foot, and the named popover is opened as a plain magenta box, 200px by
    100px, 120px down the view. At 390px as a phone shows it, from six places of the page, a full-page shot of the
    clip is taken first to see whether it moves the page (the page is put back after it); then the stage and the box
    are captured as a reading clips them, the page's scroll read before and straight after every shot. From every
    place the capture reads with no full-page shot, in two or more shots of the view, none of which moved the page,
    the page is where it was after it, the box is drawn once, whole, where it stands at that scroll, and both bands
    are drawn where the stage stands; from at least one place the full-page shot moved the page. Then, from that
    place, a page that moves before every shot of the view is red by name as the check's own red, and so is one that
    closes the box while the capture scrolls through the stage, the page back where it was both times. */
const PIECES = '.sr-stage[data-part="button"] { padding-bottom: 1200px; border-top: 40px solid rgb(0, 0, 200); border-bottom: 40px solid rgb(0, 160, 0); border-radius: 0; } #button-pop { inset: auto; top: 120px; left: 40px; width: 200px; height: 100px; margin: 0; padding: 0; border: 0; border-radius: 0; box-shadow: none; outline: none; background: rgb(255, 0, 255); color: rgb(255, 0, 255); font-size: 0; }'
const STOOD = /the check could not read \(not a fault of the part\): the capture was taken \d+ times, and the last time, taken in pieces of the view, a box placed against the view stood elsewhere once the page was put back: /
const phonePieces = () =>
  onPage(PIECES, 'reduce', async (page) => {
    const W = page.barkCheck
    const where = () => W(() => scrollY)
    // The page's first full-page shot, with nothing open (reading.mjs).
    await capture(page, W, { x: 0, y: 0, w: 8, h: 8 })
    await W((_, mark) => (document.getElementById('button-pop').showPopover(), window.__barkCheck.still('the box opened for the row', mark)))
    const geo = await W(() => {
      const s = document.querySelector('[data-part="button"]').getBoundingClientRect()
      return { top: s.top + scrollY, foot: s.bottom + scrollY, h: innerHeight, most: document.documentElement.scrollHeight - innerHeight }
    })
    const go = (top) => W((top, mark) => (scrollTo({ left: 0, top, behavior: 'instant' }), window.__barkCheck.still('the page scrolled for the row', mark)), top)
    // The stage and the open box, as a reading clips them (reading.mjs).
    const clipNow = () =>
      W(() => {
        const [stage, box] = ['[data-part="button"]', '#button-pop'].map((s) => {
          const r = document.querySelector(s).getBoundingClientRect()
          return { x: r.left + scrollX, y: r.top + scrollY, r: r.right + scrollX, b: r.bottom + scrollY }
        })
        const [x, y] = [Math.floor(Math.min(stage.x, box.x)), Math.floor(Math.min(stage.y, box.y))]
        return { x, y, w: Math.ceil(Math.max(stage.r, box.r)) - x, h: Math.ceil(Math.max(stage.b, box.b)) - y, stage, box }
      })
    // What the capture draws: its size, every magenta pixel's count and bounds, and the bands 30px in from the
    // stage's right edge, outside the box's columns.
    const drawnIn = (png, c) =>
      W(async ([png, c]) => {
        const bitmap = await createImageBitmap(new Blob([Uint8Array.from(atob(png), (ch) => ch.charCodeAt(0))], { type: 'image/png' }))
        const g = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d', { willReadFrequently: true })
        g.drawImage(bitmap, 0, 0)
        const { data } = g.getImageData(0, 0, bitmap.width, bitmap.height)
        const k = bitmap.width / c.w
        let [n, x0, y0, x1, y1] = [0, Infinity, Infinity, -1, -1]
        for (let y = 0; y < bitmap.height; y++)
          for (let x = 0; x < bitmap.width; x++) {
            const i = (y * bitmap.width + x) * 4
            if (data[i] !== 255 || data[i + 1] !== 0 || data[i + 2] !== 255) continue
            n++
            ;[x0, y0, x1, y1] = [Math.min(x0, x), Math.min(y0, y), Math.max(x1, x), Math.max(y1, y)]
          }
        const at = (x, y) => {
          const i = (Math.floor((y - c.y) * k) * bitmap.width + Math.floor((x - c.x) * k)) * 4
          return `${data[i]}, ${data[i + 1]}, ${data[i + 2]}`
        }
        const col = c.stage.r - 30
        return {
          size: bitmap.height === Math.round(c.h * k) && bitmap.width === Math.round(c.w * k),
          box: n ? { n: n / (k * k), x: x0 / k + c.x, y: y0 / k + c.y, w: (x1 + 1 - x0) / k, h: (y1 + 1 - y0) / k } : null,
          blue: [2, 20, 38].map((d) => at(col, c.stage.y + d)),
          green: [2, 20, 38].map((d) => at(col, c.stage.b - d)),
        }
      }, [png, c])
    // The page's scroll before and straight after every shot.
    const watched = (before = async () => {}) => {
      const shots = []
      return {
        shots,
        screenshot: async (o) => {
          await before(o)
          const from = await where()
          const png = await page.screenshot(o)
          shots.push({ full: o.fullPage, from, to: await where() })
          return png
        },
      }
    }
    const places = [...new Set([geo.top + 100, 300, 656, 1022, 1128, geo.foot - geo.h - 100].map((y) => Math.max(0, Math.min(geo.most, Math.round(y)))))]
    let [held, moving] = [geo.foot - geo.top > geo.h + 400, null]
    for (const y of places) {
      await go(y)
      const before = await where()
      const c = await clipNow()
      // A full-page shot of the clip, as the capture took one before: does it move the page from here?
      await page.screenshot({ clip: { x: c.x, y: c.y, width: c.w, height: c.h }, fullPage: true, scale: 'device', caret: 'initial' })
      const full = await where()
      await go(y)
      if (full !== before && moving === null) moving = before
      const fake = watched()
      const png = await capture(fake, W, { x: c.x, y: c.y, w: c.w, h: c.h }).catch((e) => String(e.message))
      const after = await where()
      const seen = /^[A-Za-z0-9+/]+=*$/.test(png) ? await drawnIn(png, c) : null
      const box = seen?.box
      const right = seen && seen.size && box && box.n === 200 * 100 && box.x === c.box.x && box.y === c.box.y && box.w === 200 && box.h === 100 && seen.blue.every((p) => p === '0, 0, 200') && seen.green.every((p) => p === '0, 160, 0')
      console.log(`    the page at ${before}px of ${geo.most}px, the stage ${Math.round(geo.foot - geo.top)}px tall in a ${geo.h}px view, the box at ${c.box.y}px: a full-page shot of the clip moves the page to ${full}px; the capture: ${fake.shots.length} shot(s), ${fake.shots.map((s) => `${s.full ? 'full page' : 'view'} ${s.from}px to ${s.to}px`).join(', ')}; ${seen ? `read: the box ${box ? `${box.n}px² at ${box.x}, ${box.y}, ${box.w} by ${box.h}` : 'not drawn'}, the top band ${seen.blue.join(' / ')}, the foot band ${seen.green.join(' / ')}` : png.slice(0, 300)}; the page at ${after}px after it`)
      held = held && Boolean(right) && after === before && fake.shots.length > 1 && fake.shots.every((s) => !s.full && s.from === s.to)
    }
    console.log(`    a full-page shot of the clip moved the page ${moving === null ? 'from no place' : `from ${moving}px among others`}`)
    if (moving === null) return false
    // From a place where a full-page shot moves the page: a page that moves before every shot of the view, and one
    // that closes the box while the capture scrolls through the stage.
    const red = async (what, re, before) => {
      await go(moving)
      const c = await clipNow()
      const fake = watched(before)
      const got = await capture(fake, W, { x: c.x, y: c.y, w: c.w, h: c.h }).then(() => 'read', (e) => String(e.message))
      const after = await where()
      console.log(`    ${what}: ${fake.shots.length} shot(s), ${fake.shots.filter((s) => !s.full).length} of the view; the capture ${got.slice(0, 300)}; the page at ${after}px after it, ${moving}px before`)
      return re.test(got) && after === moving
    }
    const moves = await red('the page moves 40px before every shot of the view', MOVED, async (o) => {
      if (!o.fullPage) await W((top) => scrollTo({ left: 0, top, behavior: 'instant' }), moving + 40)
    })
    let views = 0
    const closes = await red('the page closes the box before the second shot of the view', STOOD, async (o) => {
      if (!o.fullPage && ++views === 2) await W(() => document.getElementById('button-pop').hidePopover())
    })
    return held && moves && closes
  }, PHONE)

/** A capture in pieces that is not sound falls back to the full-page shot, under its guard. At 1440px, the stage of
    the row above (1200px taller, the magenta box open in the top layer) and the page's first button planted fixed to
    the view, outside the top layer (the index's list, the page's one sticky box, planted static): once the page is
    scrolled for a piece below the view, that button stands in it, and the check hides no such box, so the capture is
    taken as a full-page shot. With the page left alone it reads as that shot, the last of its shots; with a page that
    moves 40px before every full-page shot it is red by name as the check's own red. The page is where it was after
    both. */
const FALLBACK = `${PIECES} .sr-index ul { position: static; } html[data-pin] #button-primary { position: fixed; top: 300px; left: 200px; }`
const piecesFallback = () =>
  onPage(FALLBACK, 'reduce', async (page) => {
    const W = page.barkCheck
    const where = () => W(() => scrollY)
    await capture(page, W, { x: 0, y: 0, w: 8, h: 8 })
    await W((_, mark) => (document.getElementById('button-pop').showPopover(), window.__barkCheck.still('the box opened for the row', mark)))
    await W(() => window.__barkCheck.restyle('pins set or taken off', () => document.documentElement.setAttribute('data-pin', '')))
    const top = await W(() => Math.round(document.querySelector('[data-part="button"]').getBoundingClientRect().top + scrollY) + 100)
    await W((top, mark) => (scrollTo({ left: 0, top, behavior: 'instant' }), window.__barkCheck.still('the page scrolled for the row', mark)), top)
    const before = await where()
    const clip = await W(() => {
      const [stage, box] = ['[data-part="button"]', '#button-pop'].map((s) => document.querySelector(s).getBoundingClientRect())
      const [x, y] = [Math.floor(Math.min(stage.left, box.left) + scrollX), Math.floor(Math.min(stage.top, box.top) + scrollY)]
      return { x, y, w: Math.ceil(Math.max(stage.right, box.right) + scrollX) - x, h: Math.ceil(Math.max(stage.bottom, box.bottom) + scrollY) - y }
    })
    const take = async (what, moves) => {
      const shots = []
      const fake = {
        screenshot: async (o) => {
          if (moves && o.fullPage) await W((top) => scrollTo({ left: 0, top, behavior: 'instant' }), before + 40)
          const png = await page.screenshot(o)
          shots.push(o.fullPage ? 'full page' : 'view')
          return png
        },
      }
      const got = await capture(fake, W, clip).then(() => 'read', (e) => String(e.message))
      const after = await where()
      console.log(`    ${what}, the page at ${before}px, the clip ${clip.h}px tall: ${shots.length} shot(s), ${shots.join(', ')}; the capture ${got.slice(0, 300)}; the page at ${after}px after it`)
      return { got, shots, back: after === before }
    }
    const still = await take('the page left alone', false)
    const moving = await take('the page moved 40px before every full-page shot', true)
    return (
      still.got === 'read' && still.back && still.shots.at(-1) === 'full page' &&
      MOVED.test(moving.got) && moving.back && moving.shots.filter((s) => s === 'full page').length === 3
    )
  })

export const REST_CASES = [
  {
    name: 'at rest: a box hidden for the capture behind it and drawn again reads at its new opacity at once; the change starts no transition and the checker adds no animation',
    captures: true,
    direct: undone,
  },
  {
    name: 'at rest: a box held at opacity 0 by its own style reads so and is red; a page still moving by its own rule is red by name as the check\'s own red',
    direct: ownLook,
  },
  { name: 'at rest: every way the checker reads a look is gated, and on a moving page each is red by name', direct: walk },
  { name: 'at rest: twelve ways to change a look outside restyle each leave the next read red by name, never mid-way', direct: plants },
  { name: 'at rest: motion declared on ::placeholder, ::marker or ::file-selector-button, and a shadow root on the page, are red by name', direct: unseen },
  { name: "at rest: the checker's skin switch reads at rest straight after on a sound page, and is red by name on a page moving by its own rule", direct: skinSwitch },
  { name: 'at rest: every motion property of the vocabulary is read under its own rule, and is red by name where the check cannot see it', direct: everyKind },
  { name: 'at rest: a key the checker presses leaves the page at rest before the next read, under reduced motion and outside it', direct: keyAct },
  { name: 'at rest: what the check reads about motion holds in every state the checker puts a page in, under reduced motion and outside it', direct: everyState },
  {
    name: "at rest: after a key, a page that writes an attribute by script is read once a frame passes with no change: changes in bursts are read at a quiet frame, never red mid-way, one set and taken off inside each frame reads at once, and one on every frame is red past the bound naming the key and what changed, never by the wait's own look at focus",
    direct: writesAfterKey,
  },
  {
    name: 'at rest: a page moved on every frame by a script of its own, a frame loop writing a style, a rule written through the sheet or a scroll position, makes the next reading and hit test red by name, naming the read and what changed, and no capture is taken, under reduced motion and outside it',
    direct: loops,
  },
  {
    name: "at rest: a capture during which the page moves puts the page back; with a box fixed to the view in the clip it is taken again, and red by name as the check's own red when the page moves during every shot; with none it is read as taken; the read straight after finds the page at rest",
    captures: true,
    direct: captureMoves,
  },
  {
    name: "at rest: a capture whose clip lies inside the view leaves the page's scroll as it was, read before and after each shot, on a page that moves under a full-page capture, and reads what a full-page shot draws, at 1440px and at 390px as a phone shows it",
    captures: true,
    direct: captureInView,
  },
  {
    name: "at rest: a shot of the view taken when the page moved after the view was read, with no box placed against the view in the clip, is taken again, and red by name as the check's own red when the page moves before every shot",
    captures: true,
    direct: captureViewMoves,
  },
  {
    name: 'at rest: a stage whose place moves when the first full-page shot lays the page out again is captured where it stands after that shot',
    captures: true,
    direct: firstShotMoves,
  },
  {
    name: 'at rest: a stage taller than the phone view, with a box open in the top layer in its clip, is captured in pieces of the view without the page moving; a page that moves or closes the box during those pieces is red by name',
    captures: true,
    direct: phonePieces,
  },
  {
    name: 'at rest: a capture not sound in pieces of the view, a box placed against the view outside the top layer standing in a piece once scrolled, is taken as a full-page shot, read as taken when the page stays and red by name when it moves during every shot',
    captures: true,
    direct: piecesFallback,
  },
].map((c) => ({ ...c, atRest: true }))
