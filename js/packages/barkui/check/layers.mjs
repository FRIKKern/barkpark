// The top layer. An open popover or a modal dialog is drawn over the page, not inside its DOM parent: its box can
// stand outside the stage's box, and what is behind it is whatever the page draws there, not its parent's
// background. A part names each top-layer box of its own in part.json "layers", with the real input that opens it
// and the input that closes it (docs/PARTS.md "The top layer"). The check opens each one in every view the stage
// is read in, reads the stage with it open (reading.mjs), and closes it again. While a named box is open:
// - the capture covers the stage and the box;
// - the ground behind the box is read from a capture of the page with the open boxes hidden, at the place each
//   thing stands (probes.mjs effectiveBg asks state.under), never from the box's DOM parent;
// - a thing outside the box that the box covers, and everything a modal box blocks, is not read in that reading:
//   each is read in the reading with the box closed.
// What no layer names fails by name, in two ways:
// - Every element that can enter the top layer (a dialog, or an element that carries popover) and that the page
//   holds at any moment, in the document at load or added or given popover later, must be named by a layer, whether
//   or not it ever opens. A world of the check's own watches the page from its first frame (census, below), and
//   each reading and each look after real input names what it has seen that no layer names, once per page. Every
//   element it sees arrive is read with its open shadow root, so a host that arrives carrying one (cloned, adopted)
//   is read on arrival. A root comes to exist in these ways only, each seen at once or refused by name:
//   - a script calls attachShadow: a hook set in the page before any of its script tells the census at once,
//     wherever the host stands (tellRoots, below; the page cannot take it away);
//   - a script clones a host whose root is clonable (cloneNode, importNode or a range's cloneContents; a range's
//     extractContents moves it): the copy is told as the call returns, so each open root in it is watched from then
//     (tellRoots);
//   - the parser meets a declared root while it parses example.html: refused as the part is read, by the word
//     shadowroot on any line (build/parts.mjs);
//   - markup is written into a document (document.write or writeln): once this document is parsed, any write into
//     it, and document.open, is refused by name. Written markup is parsed like the rest while this document is
//     parsing, and always in a document parseHTMLUnsafe or parseHTML made or cloneNode copied, whose parser makes
//     declared roots, so a write into any document that may name a declared root (shadowroot, the name split
//     across two writes into one document too) is refused by name and writes nothing; and while this document is
//     parsing, so is a write that leaves a tag open, which the page's own markup after the script would finish, and
//     one that holds a comment ("<!") or an element whose text is not read as tags (textarea, script, svg and the
//     like), which can hide a tag left open (tellRoots). A document is known by what it is, not by its prototype,
//     which the page can take away and still borrow write;
//   - script parses markup that declares a root (shadowrootmode) with setHTMLUnsafe, setHTML, parseHTMLUnsafe or
//     parseHTML, the calls that make declared roots (the two safe ones when their sanitizer lets the template
//     through): refused by name, and nothing is parsed (tellRoots). The two Unsafe ones also refuse plain markup
//     under Trusted Types while a default policy is set or with an options object, either of which can rewrite it
//     inside the call. Markup with no declared root parses as usual. innerHTML, outerHTML, insertAdjacentHTML,
//     createContextualFragment and DOMParser parse a declared root as a plain template and make no root;
//   - another window attaches one with its own attachShadow: every frame in the page and window.open are refused
//     by name, and the part's context holds the check's own two pages and no other: any other page is refused by
//     name.
// - A box open in the top layer that no layer names fails at every moment the check judges or drives the part: each
//   reading, each Tab stop of the focus walk, each press step, each driven state, and each layer's open and close.
// A layer's box opens at once on its input: one not open once its input settles fails by name, so a box that opens
// late (a tooltip with a delay) cannot pass as named. The one limit: a box the page never holds while the check has
// it open, up to the check's last look (one made only after an input the check never gives), or one only inside a
// closed shadow root, is not seen.
import { click, pointTo, press } from './acts.mjs'
import { settlePage } from './guard.mjs'
import { checkPage, limit, pageDeadline, withPageCleanup } from './limit.mjs'
import { HOLDER_UNREAD, HOLDERS_UNLISTED, placementSource, SHADOW_ABOVE } from './placement.mjs'
import { source } from './probes.mjs'

const CENSUS_TIMEOUT_MS = 5000
const HOLDER_TIMEOUT_MS = 5000

/** Runs in the check's world, after installHelpers, installBoundary and installDrawn (it is serialised). */
export function installLayers() {
  const h = window.__barkCheck
  const page = (r) => ({ x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height })
  const meets = (a, b) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
  /** Every box open in the top layer, and which of them the part names: the boxes its `layers` select. */
  const layers = (root, boxes) => {
    const named = new Set(boxes.map((s) => root.querySelector(s)).filter(Boolean))
    const open = [...document.querySelectorAll(h.TOP)]
    h.state.open = open.filter((b) => named.has(b))
    return { boxes: h.state.open.map((b) => page(b.getBoundingClientRect())), unnamed: open.filter((b) => !named.has(b)).map((b) => h.describe(b)) }
  }
  /** The boxes open in the top layer now that no layer names, without touching what a reading keeps. */
  const unnamed = (root, boxes) => {
    const named = new Set(boxes.map((s) => root.querySelector(s)).filter(Boolean))
    return [...document.querySelectorAll(h.TOP)].filter((b) => !named.has(b)).map((b) => h.describe(b))
  }
  /** Whether an element is not read while a named box is open: a modal box blocks all outside it, and any open box
      covers what is outside it under its own box. */
  const behind = (el) => {
    const open = h.state.open ?? []
    if (!open.length || open.some((b) => b.contains(el))) return false
    if (open.some((b) => b.matches(':modal'))) return true
    const r = page(el.getBoundingClientRect())
    return open.some((b) => meets(r, page(b.getBoundingClientRect())))
  }
  // The open boxes and their backdrops, hidden (true) or drawn again (false), by a first-layer sheet of the check's
  // own: the capture taken so is what the page draws behind them. Both ways go through restyle (probes.mjs), so a
  // read after either sees the boxes as they now are, with no transition of the checker's own still running.
  let hide = null
  const hideLayers = (on) =>
    h.restyle('the open boxes hidden or drawn again', () => {
      hide?.remove()
      hide = null
      if (!on) return
      hide = document.createElement('style')
      hide.textContent = `@layer barkui-check { :is(${h.TOP}) { opacity: 0 !important; } :is(${h.TOP})::backdrop { background: transparent !important; } }`
      document.head.prepend(hide)
    })
  /** Whether the open boxes are hidden now (a capture taken in pieces asks, capture.mjs). */
  const layersHidden = () => hide !== null
  // The elements whose ground was read from a capture behind the open boxes that was not taken (skipUnder).
  let unseen = []
  // The check publishes decoded pixels in a separate call once the decode has answered within its deadline.
  let decodedUnder = null
  const decodeUnder = async (png, clip, scale) => {
    const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0))
    const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }))
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height)
    const g = canvas.getContext('2d', { willReadFrequently: true })
    g.drawImage(bitmap, 0, 0)
    const { data } = g.getImageData(0, 0, bitmap.width, bitmap.height)
    decodedUnder = (el) => {
      const r = page(el.getBoundingClientRect())
      const seen = []
      for (let i = 1; i < 6; i++)
        for (let j = 1; j < 6; j++) {
          const x = Math.floor((r.x + (r.w * i) / 6 - clip.x) * scale)
          const y = Math.floor((r.y + (r.h * j) / 6 - clip.y) * scale)
          if (x < 0 || y < 0 || x >= bitmap.width || y >= bitmap.height) return null
          const k = (y * bitmap.width + x) * 4
          seen.push([data[k], data[k + 1], data[k + 2]])
        }
      const mid = (n) => seen.map((p) => p[n]).sort((a, b) => a - b)[seen.length >> 1]
      return [mid(0), mid(1), mid(2), 1]
    }
  }
  /** Keeps the page as drawn behind the open boxes. state.under(el) samples the colour where el stands. */
  const under = (keep) => {
    unseen = []
    h.state.under = keep ? decodedUnder : null
    decodedUnder = null
  }
  /** No capture behind the open boxes, as nothing in them stands on it (seeThrough, probes.mjs): a ground read from
      it all the same reads as no colour, as with no capture, and is noted by its element; unseenUnder() names each. */
  const skipUnder = () => {
    unseen = []
    h.state.under = (el) => (unseen.push(h.describe(el)), null)
  }
  const unseenUnder = () => [...new Set(unseen)]
  Object.assign(h, { layers, unnamed, behind, hideLayers, layersHidden, decodeUnder, under, skipUnder, unseenUnder })
}

/** Real input on the page: focus, the pointer moved away (`leave`), a click or the pointer at a control's centre
    (only once it is what is on top there), then keys. */
async function drive(page, part, step, what) {
  if (step.focus)
    await page.barkCheck(([n, s]) => {
      const el = document.querySelector(`[data-part="${n}"] ${s}`)
      el?.focus({ preventScroll: true })
      el?.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
    }, [part.name, step.focus])
  if (step.leave) await pointTo(page, 0, 0)
  for (const [how, sel] of [['click', step.click], ['hover', step.hover]]) {
    if (!sel) continue
    const at = await page.barkCheck(([n, s]) => {
      const el = document.querySelector(`[data-part="${n}"] ${s}`)
      if (!el) return { miss: 'is not in the stage' }
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })
      const r = el.getBoundingClientRect()
      const [x, y] = [r.left + r.width / 2, r.top + r.height / 2]
      const top = document.elementFromPoint(x, y)
      return el === top || el.contains(top) ? { x, y } : { miss: `is not what a click at its centre reaches: ${window.__barkCheck.describe(top)} is on top` }
    }, [part.name, sel])
    if (at.miss) throw new Error(`${what}: ${sel} ${at.miss}`)
    if (how === 'click') await click(page, at.x, at.y)
    else await pointTo(page, at.x, at.y)
  }
  for (const key of step.keys ?? []) await press(page, key)
  await settlePage(page)
}

/** The fail for a box open in the top layer that no layer names, the same at every judged moment. */
export const UNNAMED = (at) => `${at} is open in the top layer during the reading, and no layer in part.json names it`
/** The fail for an element that can enter the top layer and that no layer names, open or not. */
export const UNNAMED_CAN = (at) => `${at} can open in the top layer (a dialog, or it carries popover), and no layer in part.json names it`
/** The fail for a frame anywhere in the page: another window, whose attachShadow and boxes the census does not watch. */
export const FRAME = (at) => `${at} is a frame, another window in the page, which the check does not watch; a part makes none`
/** Why a declared shadow root is refused: it comes with no attachShadow call. */
const UNSEEN = 'a declared root comes with no attachShadow call, so the check does not see it at once'
/** The fail for a parsing call given markup that declares a shadow root. The Unsafe calls take plain markup a
    default Trusted Types policy may rewrite inside the call, after the check reads it. */
const PARSED_ROOT = (call) => `the page called ${call} with markup that declares a shadow root (shadowrootmode), or with plain markup while a default Trusted Types policy is set or with an options object, either of which can rewrite it after the check reads it, which the check refuses: ${UNSEEN}`
const SANITIZED_ROOT = (call) => `the page called ${call} with markup that declares a shadow root (shadowrootmode), which the check refuses: the sanitizer keeps a declared root when its options let the template through, and ${UNSEEN}`
const WRITTEN_ROOT = (call) => `the page called ${call} with markup that may declare a shadow root (shadowroot), or with plain markup while a default Trusted Types policy is set, or, while the page was parsing, with markup that leaves a tag open or holds a comment or an element whose text is not read as tags (textarea, script, svg and the like), which can hide one, which the check refuses: markup written while the page parses, or into a document parseHTMLUnsafe, parseHTML or cloneNode made, is parsed like the rest, a tag left open is finished by the page's own markup after the script, and ${UNSEEN}`
/** The fail for a call the page's world refuses (tellRoots): the call, and why. */
export const REFUSED = {
  'window.open': 'the page called window.open, which the check refuses: another window, which the check does not watch',
  'document.write': 'the page called document.write after it was parsed, which the check refuses: it starts the document again, and the check\'s watch with it',
  'document.writeln': 'the page called document.writeln after it was parsed, which the check refuses: it starts the document again, and the check\'s watch with it',
  'document.write declared': WRITTEN_ROOT('document.write'),
  'document.writeln declared': WRITTEN_ROOT('document.writeln'),
  'document.open': 'the page called document.open, which the check refuses: it starts the document again, and the check\'s watch with it',
  setHTMLUnsafe: PARSED_ROOT('setHTMLUnsafe'),
  parseHTMLUnsafe: PARSED_ROOT('parseHTMLUnsafe'),
  setHTML: SANITIZED_ROOT('setHTML'),
  parseHTML: SANITIZED_ROOT('parseHTML'),
  page: 'another page came into the part\'s context, which the check refuses: the context holds the check\'s own two pages and no other',
}
/** The fail for a census set on a context that does not hold exactly the check's own two pages. */
export const NOT_OWN = 'the census is set on a context that does not hold exactly the check\'s own two pages (the part\'s page and the reference page, both opened before the census): the context holds the check\'s own two pages and no other'
/** How a selftest case's check run touched the top layer, by what it did, not by its name: its part names a layer,
    or the run says one of the top layer's fails (a box no layer names, open or not; a frame; a refused call).
    Empty when it did neither. */
export function topLayerTouch(layers, proof) {
  if (layers?.length) return 'its part names a layer'
  const text = JSON.stringify(proof ?? {})
  const hit = [UNNAMED(''), UNNAMED_CAN(''), FRAME(''), ...Object.values(REFUSED)].find((s) => text.includes(JSON.stringify(s.trim()).slice(1, -1)))
  return hit ? `its run says "${hit.trim()}"` : ''
}
/** What the census tells, as the fail it is. */
const said = ({ kind, at }) => (kind === 'frame' ? FRAME(at) : kind === 'call' ? REFUSED[at] : UNNAMED_CAN(at))

/** Runs in the census world from the page's first frame (it is serialised): it notes every element that can enter
    the top layer, with the part whose stage held it when it was seen (null outside every stage), in the document and
    in each open shadow root, as it arrives or gains popover, and watches each open root from the moment
    attachShadow makes it (told by tellRoots). It also notes every frame (another window), and each call tellRoots
    refuses. __barkCensus(part, boxes) tells, once per page, each one seen for that part or outside every stage that
    none of the part's layers selects. `placement` (placement.mjs placementSource) watches each document and open
    root the census watches; __barkPlacement(part) is its fails for the part. docs/PARTS.md "Placement" says what
    is read and when. `script` is false on a page with no script. */
function census(placement, script) {
  const CAN = 'dialog, [popover]'
  const FRAMES = 'iframe, frame, object, embed, fencedframe'
  const seen = new Map()
  const told = new Set()
  const roots = new WeakSet()
  const live = {
    parent: (n) => n.parentNode,
    children: (n) => n.children ?? [],
    connected: (n) => n.isConnected,
  }
  const up = (n, dom) => n instanceof ShadowRoot ? n.host : dom.parent(n)
  const owner = (n, dom) => {
    for (let e = n; e; e = up(e, dom)) if (e.dataset?.part) return e.dataset.part
    return null
  }
  const records = (list) => {
    const parents = new Map()
    const children = new Map()
    const connectedAt = (node) => {
      for (let n = node; n; n = up(n, dom)) if (n === document) return true
      return false
    }
    const dom = {
      parent: (n) => parents.has(n) ? parents.get(n) : live.parent(n),
      children: (n) => children.has(n) ? [...children.get(n)] : live.children(n),
      connected: connectedAt,
    }
    // Rewind removals and insertions so scans use the connections and children each record saw.
    for (let i = list.length - 1; i >= 0; i--) {
      const m = list[i]
      if (m.type !== 'childList') continue
      if (!children.has(m.target)) children.set(m.target, new Set(m.target.children))
      const siblings = children.get(m.target)
      for (const n of m.addedNodes) {
        parents.set(n, null)
        siblings.delete(n)
      }
      for (const n of m.removedNodes) {
        parents.set(n, m.target)
        if (n.nodeType === 1) siblings.add(n)
      }
    }
    for (const m of list) {
      if (m.type === 'attributes') {
        if (connectedAt(m.target)) take(m.target, dom)
        continue
      }
      const siblings = children.get(m.target)
      for (const n of m.removedNodes) {
        parents.set(n, null)
        siblings.delete(n)
      }
      for (const n of m.addedNodes) {
        parents.set(n, m.target)
        if (n.nodeType === 1) siblings.add(n)
      }
      if (m.addedNodes.length && connectedAt(m.target)) for (const n of m.addedNodes) take(n, dom)
    }
  }
  const mo = new MutationObserver(records)
  const describe = (el) => `${el.tagName.toLowerCase()}${el.id ? '#' + el.id : ''} "${(el.textContent || '').trim().slice(0, 30)}"`
  const placed = placement(script, (part) => [...seen].filter(([el, v]) => v.kind === 'can' && (part === undefined || v.of === part)).map(([el]) => el), describe)
  const watch = (r) => {
    mo.observe(r, { childList: true, subtree: true, attributes: true, attributeFilter: ['popover'] })
    placed.watch(r)
  }
  function take(n, dom = live) {
    if (!n || (n.nodeType !== 1 && n.nodeType !== 11)) return
    if (n instanceof ShadowRoot) {
      if (n.mode !== 'open') return
      if (!roots.has(n)) {
        if (!dom.connected(n)) return
        if (n.ownerDocument === document) {
          roots.add(n)
          watch(n)
        } else if (dom === live) return
        // Replay can still read children of a root that has since been adopted.
      }
    }
    const pending = [n]
    while (pending.length) {
      const e = pending.pop()
      if (e.nodeType === 1) {
        if (e.matches(CAN) && !seen.has(e)) seen.set(e, { of: owner(e, dom), kind: 'can' })
        if (e.matches(FRAMES) && !seen.has(e)) seen.set(e, { of: owner(e, dom), kind: 'frame' })
        const root = e.shadowRoot
        if (root && (dom !== live || !roots.has(root))) take(root, dom)
      }
      const children = dom.children(e)
      for (let i = children.length - 1; i >= 0; i--) pending.push(children[i])
    }
  }
  watch(document)
  if (document.documentElement) take(document.documentElement)
  addEventListener('barkui-placement-parent', (e) => {
    const parent = e.relatedTarget
    // Replay the host's arrival before a mutation can add evidence that exists only after it detached.
    if (parent instanceof Node && parent.getRootNode() instanceof ShadowRoot) records(mo.takeRecords())
    placed.watchDetachedParent(parent)
  }, true)
  const takeConnected = (target) => {
    records(mo.takeRecords())
    if (target?.isConnected && target.ownerDocument === document) take(target)
  }
  addEventListener('barkui-census-roots', (e) => takeConnected(e.relatedTarget), true)
  // The host, at once inside attachShadow, before the page can put anything in its new root.
  addEventListener('barkui-census-root', (e) => takeConnected(e.composedPath()[0]), true)
  // Each call REFUSED names (tellRoots).
  const calls = ['window.open', 'document.write', 'document.writeln', 'document.write declared', 'document.writeln declared', 'document.open', 'setHTMLUnsafe', 'parseHTMLUnsafe', 'setHTML', 'parseHTML']
  for (const at of calls)
    addEventListener(`barkui-census-${at}`, () => seen.has(at) || seen.set(at, { of: null, kind: 'call' }), true)
  globalThis.__barkPlacement = (part) => {
    // Every box seen so far, even one given popover and gone again since the last delivery.
    records(mo.takeRecords())
    if (document.documentElement) take(document.documentElement)
    return placed.look(part)
  }
  globalThis.__barkHolders = (part) => placed.holders(part)
  globalThis.__barkCensus = (part, boxes) => {
    records(mo.takeRecords())
    if (document.documentElement) take(document.documentElement)
    const stage = document.querySelector(`[data-part="${CSS.escape(part)}"]`)
    const named = new Set(boxes.map((s) => stage?.querySelector(s)).filter(Boolean))
    const out = []
    for (const [el, { of, kind }] of seen) {
      if (told.has(el) || (of !== null && of !== part) || named.has(el)) continue
      if (kind === 'can' && !el.isConnected && of === part && boxes.some((s) => el.matches(s))) continue
      told.add(el)
      out.push({ kind, at: kind === 'call' ? el : describe(el) })
    }
    return out
  }
}

/** Runs in the page's own world before any of its script, in this window and in every frame (it is serialised).
    attachShadow tells the census each host the moment its root exists, by an event the census hears first, and a
    clone that carries an open root is told as the call that made it returns. What would put a window or a document
    out of the census's sight is refused and told by name instead: window.open, and document.open, write and writeln
    once the document is parsed; a write into any document that may declare a shadow root, and one that leaves a tag
    open, or holds a comment or an element whose text is not read as tags, while the document is parsing; and
    setHTMLUnsafe, setHTML, parseHTMLUnsafe and parseHTML given markup that may declare one, which parse nothing.
    Attribute mutations bring a style attribute up to date before replacing or removing it. Chromium serialises writes
    through el.style or attributeStyleMap on read, and placement needs that value in the mutation record (placement.mjs).
    Lifecycle and DOM hooks start observation before custom element reactions and mutations can change markup just
    parsed into a root. Mutation hooks also let placement observe detached trees before they change. The page cannot
    remove or replace these hooks, or pass them by taking away or swapping a prototype: what a hook is called on is
    known by a native getter of its interface, not by its prototype. */
function tellRoots() {
  const [apply, define, send, Ev, win, doc] = [Reflect.apply, Object.defineProperty, EventTarget.prototype.dispatchEvent, Event, window, document]
  const { get: read, deleteProperty } = Reflect
  const { getOwnPropertyDescriptor: descriptor, getPrototypeOf, isExtensible } = Object
  const { prototype: element } = Element
  const { prototype: shadow } = ShadowRoot
  const getAttr = element.getAttribute
  const [elementAll, fragmentAll, documentAll] = [element, DocumentFragment.prototype, Document.prototype].map((p) => p.querySelectorAll)
  const { get: rootOf } = descriptor(element, 'shadowRoot')
  const { get: lengthOf } = descriptor(NodeList.prototype, 'length')
  const { slice } = String.prototype
  const { exec } = RegExp.prototype
  // A declared root's attribute, and the word any of its attributes starts with.
  const [declaration, rootName] = [/shadowrootmode/i, /shadowroot/i]
  const { trustedTypes, TrustedHTML } = win
  const isTrustedHTML = trustedTypes?.isHTML
  const isTrusted = (value) => !!isTrustedHTML && apply(isTrustedHTML, trustedTypes, [value])
  const trustedText = TrustedHTML?.prototype.toString
  const policyOf = trustedTypes && descriptor(getPrototypeOf(trustedTypes), 'defaultPolicy')?.get
  const emptyHTML = trustedTypes ? trustedTypes.emptyHTML : ''
  const [attach, write, writeln, ready] = [Element.prototype.attachShadow, Document.prototype.write, Document.prototype.writeln, descriptor(Document.prototype, 'readyState').get]
  const tell = (target, type) => apply(send, target, [new Ev(type, { bubbles: true, composed: true })])
  // What a hooked call is made on is read by what it is, not by its prototype, which the page can take away or swap
  // (Object.setPrototypeOf) and still borrow the method: a getter of the hooked prototype's own, saved here, throws
  // for anything that is not of that interface. Every hooked prototype has one; a hook on one without throws at once.
  const brands = new Map()
  const { get: brandOf, set: setBrand } = Map.prototype
  const is = (call, args) => (target) => {
    try {
      apply(call, target, args)
      return true
    } catch {
      return false
    }
  }
  for (const [type, name] of [
    [Node, 'nodeType'], [Element, 'tagName'], [ShadowRoot, 'mode'], [Document, 'readyState'], [DocumentFragment, 'childElementCount'],
    [CharacterData, 'length'], [DocumentType, 'name'], [Attr, 'name'], [NamedNodeMap, 'length'], [Range, 'commonAncestorContainer'],
    [HTMLElement, 'dataset'], [globalThis.SVGElement, 'dataset'], [globalThis.MathMLElement, 'dataset'], [HTMLSelectElement, 'type'],
    [HTMLOptionsCollection, 'selectedIndex'], [HTMLTableElement, 'align'], [HTMLTableSectionElement, 'align'], [HTMLTableRowElement, 'align'],
  ]) {
    if (type) apply(setBrand, brands, [type.prototype, is(descriptor(type.prototype, name).get, [])])
  }
  // A registry has no getter: get('') reads nothing and throws for anything that is not a registry.
  apply(setBrand, brands, [CustomElementRegistry.prototype, is(CustomElementRegistry.prototype.get, [''])])
  const brand = (prototype) => {
    const of = apply(brandOf, brands, [prototype])
    if (!of) throw new Error('a hooked prototype with no brand')
    return of
  }
  const isNode = brand(Node.prototype)
  const fix = (o, k, value) => define(o, k, { value, writable: false, enumerable: true, configurable: false })
  const { prototype: node } = Node
  const getRootNodeFn = node.getRootNode
  const { get: connected } = descriptor(node, 'isConnected')
  const { get: ownerDocOf } = descriptor(node, 'ownerDocument')
  const { get: getParent } = descriptor(node, 'parentNode')
  const { get: nodeTypeOf } = descriptor(node, 'nodeType')
  const { get: ownerElementOf } = descriptor(Attr.prototype, 'ownerElement')
  const { get: documentElementOf } = descriptor(Document.prototype, 'documentElement')
  const parentOf = (el) => apply(getParent, el, [])
  const inDoc = (el) => !!el && apply(connected, el, []) && apply(ownerDocOf, el, []) === doc
  const isShadowRoot = brand(shadow)
  const connectedRoots = new WeakSet()
  const detachedRoots = new WeakSet()
  const { has: hasRoot, add: addRoot } = WeakSet.prototype
  const ParentEvent = MouseEvent
  // relatedTarget carries a DOM node into the isolated world, even when it is detached.
  const tellParent = (target, type) => apply(send, win, [new ParentEvent(type, { relatedTarget: target })])
  const watchShadowOnce = (root) => {
    const connected = inDoc(root)
    const roots = connected ? connectedRoots : detachedRoots
    if (apply(hasRoot, roots, [root])) return
    apply(addRoot, roots, [root])
    tellParent(root, connected ? 'barkui-census-roots' : 'barkui-placement-parent')
  }
  // A parsed root can run custom element callbacks before the parsing call returns.
  const ensureShadowRoot = (el) => {
    const root = apply(getRootNodeFn, el, [])
    if (isShadowRoot(root)) watchShadowOnce(root)
  }
  const watchParent = (parent) => {
    if (!parent) return
    if (inDoc(parent)) ensureShadowRoot(parent)
    else tellParent(parent, 'barkui-placement-parent')
  }
  const watchRoots = (target) => {
    const el = target === doc ? apply(documentElementOf, doc, []) : target
    if (inDoc(el)) tellParent(el, 'barkui-census-roots')
    else watchParent(el)
  }
  const watchArg = (arg) => {
    if (arg === null || typeof arg !== 'object') return
    let parent
    try {
      // The native getter accepts nodes from other realms and rejects objects that only inherit Node.prototype.
      parent = parentOf(arg)
    } catch {
      return
    }
    watchParent(arg)
    watchParent(parent)
    return arg
  }
  const watchContainer = (el) => {
    const parent = parentOf(el)
    watchParent(parent)
    return parent
  }
  const watching = (prototype, method, before, after) => {
    const receiver = brand(prototype)
    return function (...args) {
      // Leave what the native method refuses (a proxy too) to it.
      if (!receiver(this)) return apply(method, this, args)
      const parent = before(this, args)
      const result = apply(method, this, args)
      if (after) after(this, args, parent, result)
      return result
    }
  }
  const watchMethods = (prototype, methods, before, after) => {
    for (const name of methods) {
      const method = prototype[name]
      if (method) fix(prototype, name, watching(prototype, method, before, after))
    }
  }
  const watchSetter = (prototype, name, before, after) => {
    const accessor = descriptor(prototype, name)
    if (!accessor?.set) return
    define(prototype, name, { ...accessor, set: watching(prototype, accessor.set, before, after), configurable: false })
  }
  const watchGetter = (prototype, name, observe) => {
    const accessor = descriptor(prototype, name)
    define(prototype, name, { ...accessor, configurable: false, get() {
      const value = apply(accessor.get, this, [])
      if (value) observe(value, this)
      return value
    } })
  }
  const watchRootAccessor = (prototype, name) => {
    const accessor = descriptor(prototype, name)
    if (!accessor) return
    if (accessor.get) accessor.get = watching(prototype, accessor.get, ensureShadowRoot)
    if (accessor.set) accessor.set = watching(prototype, accessor.set, ensureShadowRoot)
    define(prototype, name, { ...accessor, configurable: false })
  }
  const { get: ownerOf, set: setOwner } = WeakMap.prototype
  const { prototype: registry } = CustomElementRegistry
  const defineElement = registry.define
  const lifecycle = [
    'connectedCallback', 'disconnectedCallback', 'connectedMoveCallback', 'adoptedCallback', 'attributeChangedCallback',
    'formAssociatedCallback', 'formDisabledCallback', 'formResetCallback', 'formStateRestoreCallback',
  ]
  const watchLifecycle = (callback) => {
    if (typeof callback !== 'function') return callback
    return function (...args) {
      watchParent(this)
      watchParent(parentOf(this))
      return apply(callback, this, args)
    }
  }
  fix(registry, 'define', function (...args) {
    watchRoots(doc)
    const ctor = args[1]
    const prototype = typeof ctor === 'function' && ctor.prototype
    if (!prototype || (typeof prototype !== 'object' && typeof prototype !== 'function')) return apply(defineElement, this, args)
    const parent = getPrototypeOf(prototype)
    const callbacks = []
    const extensible = isExtensible(prototype)
    for (const name of lifecycle) {
      if (!(name in prototype)) continue
      const own = descriptor(prototype, name)
      if (own ? !own.configurable : !extensible) return apply(defineElement, this, args)
      callbacks[callbacks.length] = { name, own }
    }
    // Native define saves the callbacks during registration. The original descriptors can then be restored.
    let patched = 0
    try {
      for (const { name, own } of callbacks) {
        define(prototype, name, { configurable: true, enumerable: own?.enumerable ?? false, get() {
          const callback = own
            ? (own.get ? apply(own.get, this, []) : own.value)
            : read(parent, name, this)
          return watchLifecycle(callback)
        } })
        patched++
      }
      return apply(defineElement, this, args)
    } finally {
      for (let i = patched - 1; i >= 0; i--) {
        const { name, own } = callbacks[i]
        if (own) define(prototype, name, own)
        else deleteProperty(prototype, name)
      }
    }
  })
  watchMethods(registry, ['upgrade'], (_registry, [target]) => {
    try {
      parentOf(target)
    } catch {
      return // Leave invalid arguments to native upgrade.
    }
    watchRoots(target)
  })

  const attributeOwners = new WeakMap()
  const optionOwners = new WeakMap()
  watchGetter(element, 'attributes', (attrs, el) => {
    watchParent(el)
    apply(setOwner, attributeOwners, [attrs, el])
  })
  watchMethods(element, ['getAttributeNode', 'getAttributeNodeNS'], watchParent)
  const { prototype: selectPrototype } = HTMLSelectElement
  watchGetter(selectPrototype, 'options', (options, el) => {
    watchParent(el)
    apply(setOwner, optionOwners, [options, el])
  })

  const watchStyleAttribute = (el) => {
    if (!el) return
    watchParent(el)
    apply(getAttr, el, ['style'])
  }
  const watchAttr = (attr) => watchStyleAttribute(apply(ownerElementOf, attr, []))
  watchSetter(Attr.prototype, 'value', watchAttr)
  watchSetter(node, 'nodeValue', (n) => {
    if (apply(nodeTypeOf, n, []) === 2) watchAttr(n)
  })
  watchSetter(node, 'textContent', (n) => {
    if (apply(nodeTypeOf, n, []) === 2) watchAttr(n)
    else watchParent(n)
  })
  watchMethods(NamedNodeMap.prototype, ['removeNamedItem', 'removeNamedItemNS', 'setNamedItem', 'setNamedItemNS'],
    (attrs) => watchStyleAttribute(apply(ownerOf, attributeOwners, [attrs])))

  watchMethods(selectPrototype, ['remove'], (el, args) => {
    if (args.length) watchParent(el)
    else watchContainer(el)
  })
  watchSetter(selectPrototype, 'length', watchParent)
  watchMethods(selectPrototype, ['add'], (el, args) => {
    watchParent(el)
    watchArg(args[0])
  }, watchRoots)
  const selectOf = (options) => apply(ownerOf, optionOwners, [options])
  watchMethods(HTMLOptionsCollection.prototype, ['remove'], (options) => watchParent(selectOf(options)))
  watchMethods(HTMLOptionsCollection.prototype, ['add'], (options, args) => {
    const select = selectOf(options)
    watchParent(select)
    watchArg(args[0])
    return select
  }, (_options, _args, select) => watchRoots(select))
  watchSetter(HTMLOptionsCollection.prototype, 'length', (options) => watchParent(selectOf(options)))
  watchMethods(HTMLTableElement.prototype, ['deleteRow', 'deleteTHead', 'deleteTFoot', 'deleteCaption'], watchParent)
  watchMethods(HTMLTableSectionElement.prototype, ['deleteRow'], watchParent)
  watchMethods(HTMLTableRowElement.prototype, ['deleteCell'], watchParent)

  watchMethods(node, ['appendChild', 'insertBefore', 'replaceChild'], (target, args) => {
    watchParent(target)
    watchArg(args[0])
  }, watchRoots)
  watchMethods(node, ['removeChild'], watchParent)
  for (const { prototype } of [Element, DocumentFragment, Document]) {
    watchMethods(prototype, ['append', 'prepend', 'replaceChildren', 'moveBefore'], (target, args) => {
      watchParent(target)
      for (let i = 0; i < args.length; i++) watchArg(args[i])
    }, watchRoots)
  }
  for (const { prototype } of [Element, CharacterData, DocumentType]) {
    watchMethods(prototype, ['before', 'after', 'replaceWith'], (el, args) => {
      const parent = watchContainer(el)
      for (let i = 0; i < args.length; i++) watchArg(args[i])
      return parent
    }, (_el, _args, parent) => watchRoots(parent))
    watchMethods(prototype, ['remove'], watchContainer)
  }
  watchSetter(Element.prototype, 'outerHTML', watchContainer, (_el, _args, parent) => watchRoots(parent))
  const watchAdjacent = (el) => {
    watchParent(el)
    return watchContainer(el)
  }
  watchMethods(Element.prototype, ['insertAdjacentElement'], (el, args) => {
    watchAdjacent(el)
    watchArg(args[1])
  }, (_el, _args, _parent, result) => watchRoots(result))
  watchMethods(Element.prototype, ['insertAdjacentHTML'], watchAdjacent, (el, _args, parent) => {
    watchRoots(el)
    watchRoots(parent)
  })
  // setHTMLUnsafe, setHTML, parseHTMLUnsafe and parseHTML are the calls that make declared roots after the document
  // is parsed (the two safe ones when their sanitizer lets the template through): given markup that declares one,
  // each is refused by name and parses nothing. The markup is read once, as the call reads it, and the call is given
  // what was read. The two Unsafe ones take plain markup that a default Trusted Types policy can rewrite inside the
  // call, after this read, and a getter on their options runs inside the call too, before that policy is asked, so
  // it can set one: plain markup is refused while a default policy is set, or with an options object.
  const object = (value) => value !== null && (typeof value === 'object' || typeof value === 'function')
  const refusing = (call, parse, refused, rewritable) => function (...args) {
    const markup = args[0]
    if (args.length && typeof markup !== 'symbol') {
      const trusted = rewritable && isTrusted(markup)
      const html = trusted ? apply(trustedText, markup, []) : `${markup}`
      if (apply(exec, declaration, [html]) || (rewritable && !trusted && policyOf && (apply(policyOf, trustedTypes, []) || object(args[1])))) {
        tell(win, `barkui-census-${call}`)
        return refused()
      }
      if (!trusted) args[0] = html
    }
    return apply(parse, this, args)
  }
  for (const prototype of [element, shadow]) {
    watchSetter(prototype, 'innerHTML', watchParent, watchRoots)
    for (const [name, rewritable] of [['setHTMLUnsafe', true], ['setHTML', false]]) {
      const parse = prototype[name]
      if (parse) fix(prototype, name, watching(prototype, refusing(name, parse, () => undefined, rewritable), watchParent, watchRoots))
    }
  }
  // A refused parse gives back an empty document, parsed from empty markup no default policy sees.
  for (const [name, rewritable] of [['parseHTMLUnsafe', true], ['parseHTML', false]]) {
    const parse = Document[name]
    if (parse) fix(Document, name, refusing(name, parse, () => apply(parse, Document, [rewritable ? emptyHTML : '']), rewritable))
  }
  watchSetter(HTMLElement.prototype, 'innerText', watchParent)
  watchSetter(HTMLElement.prototype, 'outerText', watchContainer)

  const { prototype: range } = Range
  const { get: startOf } = descriptor(range, 'startContainer') ?? descriptor(getPrototypeOf(range), 'startContainer')
  const { get: commonOf } = descriptor(range, 'commonAncestorContainer')
  const watchRangeStart = (selection, observe = watchParent) => {
    const start = apply(startOf, selection, [])
    observe(start)
    observe(parentOf(start))
  }
  watchMethods(range, ['insertNode'], (selection, args) => {
    watchRangeStart(selection)
    watchArg(args[0])
  }, (selection) => watchRangeStart(selection, watchRoots))
  watchMethods(range, ['surroundContents'], (selection, args) => {
    watchParent(apply(commonOf, selection, []))
    watchRangeStart(selection)
    watchArg(args[0])
  }, (selection, args) => {
    watchRoots(apply(commonOf, selection, []))
    watchRoots(args[0])
  })
  const watchRangeContents = (selection) => {
    const common = apply(commonOf, selection, [])
    watchParent(common)
    watchContainer(common)
    watchRangeStart(selection)
  }
  watchMethods(range, ['deleteContents'], watchRangeContents)
  watchMethods(range, ['extractContents'], watchRangeContents, (_range, _args, _parent, result) => watchParent(result))
  const watchAdoption = (_doc, [target]) => watchRoots(watchArg(target))
  watchMethods(Document.prototype, ['adoptNode'], watchAdoption, (_doc, _args, _parent, result) => watchArg(result))
  // A clone of a host whose root is clonable carries a copy of that root, made by no attachShadow call. A clone that
  // holds an open root is told as a detached parent as the call returns, so each open root in it is watched from then.
  const holdsRoot = (n) => {
    const type = isNode(n) ? apply(nodeTypeOf, n, []) : 0
    const all = type === 1 ? elementAll : type === 11 ? fragmentAll : type === 9 ? documentAll : null
    if (!all) return false
    if (all === elementAll && apply(rootOf, n, [])) return true
    const list = apply(all, n, ['*'])
    for (let i = 0, k = apply(lengthOf, list, []); i < k; i++) if (apply(rootOf, list[i], [])) return true
    return false
  }
  const watchClone = (_target, _args, _parent, result) => {
    if (holdsRoot(result)) watchParent(result)
  }
  const nothing = () => {}
  watchMethods(node, ['cloneNode'], nothing, watchClone)
  watchMethods(Document.prototype, ['importNode'], nothing, watchClone)
  watchMethods(range, ['cloneContents'], nothing, watchClone)
  fix(Element.prototype, 'attachShadow', function attachShadow(init) {
    const root = apply(attach, this, [init])
    watchParent(this)
    tell(this, 'barkui-census-root')
    return root
  })
  watchMethods(element, ['setAttribute', 'setAttributeNS', 'toggleAttribute'], ensureShadowRoot)
  // These methods can also be borrowed from a frame's Element prototype.
  for (const name of ['removeAttribute', 'removeAttributeNS', 'removeAttributeNode', 'setAttributeNode', 'setAttributeNodeNS']) {
    const method = element[name]
    fix(element, name, function (...args) {
      watchStyleAttribute(this)
      return apply(method, this, args)
    })
  }
  for (const type of [globalThis.HTMLElement, globalThis.SVGElement, globalThis.MathMLElement]) {
    if (!type) continue
    watchRootAccessor(type.prototype, 'style')
    watchRootAccessor(type.prototype, 'attributeStyleMap')
  }
  watchRootAccessor(element, 'attributeStyleMap')
  fix(win, 'open', function open() {
    tell(win, 'barkui-census-window.open')
    return null
  })
  fix(Document.prototype, 'open', function open() {
    tell(win, 'barkui-census-document.open')
    return this
  })
  // While the document is parsing, written markup is parsed like the rest, declared roots and all. And a write into
  // another document parses declared roots when that document's parser allows them: one made by parseHTMLUnsafe or
  // parseHTML, even the empty one a refused call gives back (write opens it), and a document cloneNode copied, this
  // one too. So into any document, a write whose markup may name one (shadowroot, the name split across two writes
  // into that document too) is refused by name and writes nothing, and so is plain markup while a default Trusted
  // Types policy is set, which rewrites it inside the call. While this document is parsing, a write that leaves a tag
  // open is refused too: the page's own markup after the script finishes that tag, and the name split across the two
  // is in neither; and so is one that holds what the tag scan does not read (hidesTags), which can hide such a tag. A
  // document is known by its readyState getter, so one whose prototype was taken away is still one. Each write is
  // read once and given as read. Once this document is parsed, any write into it is
  // refused (it starts the document again).
  const { get: carriedIn, set: carryIn } = WeakMap.prototype
  const carried = new WeakMap()
  const isDocument = brand(Document.prototype)
  const space = (c) => c === ' ' || c === '\t' || c === '\n' || c === '\f' || c === '\r'
  const letter = (c) => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  /** Whether markup that starts outside a tag leaves one open: the tokenizer's tag states (HTML "Tokenization"), so a
      quoted value that holds ">" keeps the tag open, and a slash reads as the space before an attribute. It has no
      comment, CDATA, RCDATA, RAWTEXT or script data states: "<!" ends at its first ">" here, and an element's text is
      read as tags, so markup that holds a comment, a CDATA section or such an element can read as closed and leave a
      tag open (<!-- > <x title="--><template title=">" shadow). A write that holds any of them is refused while the
      page is parsing before this is asked (hidesTags). */
  const leavesTagOpen = (markup) => {
    let at = 'data'
    for (let i = 0; i < markup.length; i++) {
      const c = markup[i]
      if (at === 'data') at = c === '<' ? 'open' : 'data'
      else if (at === 'open') at = letter(c) ? 'name' : c === '/' ? 'end' : c === '!' || c === '?' ? 'bogus' : c === '<' ? 'open' : 'data'
      else if (at === 'end') at = letter(c) ? 'name' : c === '>' ? 'data' : 'bogus'
      else if (at === 'bogus') at = c === '>' ? 'data' : 'bogus'
      else if (at === 'name') at = c === '>' ? 'data' : space(c) || c === '/' ? 'attrs' : 'name'
      else if (at === 'attrs') at = c === '>' ? 'data' : space(c) || c === '/' ? 'attrs' : 'attr'
      else if (at === 'attr') at = c === '>' ? 'data' : c === '=' ? 'value' : c === '/' ? 'attrs' : space(c) ? 'afterAttr' : 'attr'
      else if (at === 'afterAttr') at = c === '>' ? 'data' : c === '=' ? 'value' : c === '/' ? 'attrs' : space(c) ? 'afterAttr' : 'attr'
      else if (at === 'value') at = c === '>' ? 'data' : c === '"' ? 'double' : c === "'" ? 'single' : space(c) ? 'value' : 'unquoted'
      else if (at === 'double') at = c === '"' ? 'attrs' : 'double'
      else if (at === 'single') at = c === "'" ? 'attrs' : 'single'
      else if (at === 'unquoted') at = c === '>' ? 'data' : space(c) ? 'attrs' : 'unquoted'
    }
    return at !== 'data'
  }
  /** Whether markup holds what leavesTagOpen does not read: "<!" (a comment, a CDATA section, a doctype) or a start
      tag of an element whose text is not markup (RCDATA, RAWTEXT, script data, plaintext) or that holds CDATA
      sections (svg, math). */
  const hidden = /<!|<(?:script|style|textarea|title|xmp|iframe|no(?:embed|frames|script)|plaintext|svg|math)(?=[\t\n\f\r />]|$)/i
  const hidesTags = (markup) => !!apply(exec, hidden, [markup])
  for (const [k, f] of [['write', write], ['writeln', writeln]])
    fix(Document.prototype, k, function (...a) {
      const target = this
      if (!isDocument(target)) return apply(f, target, a)
      const page = target === doc
      if (page && apply(ready, doc, []) !== 'loading') return void tell(win, `barkui-census-document.${k}`)
      let text = ''
      let plain = false
      for (let i = 0; i < a.length; i++) {
        const trusted = isTrusted(a[i])
        plain ||= !trusted
        text += trusted ? apply(trustedText, a[i], []) : `${a[i]}`
      }
      const before = apply(carriedIn, carried, [target]) ?? ''
      // The last nine characters of what was asked of this document, written or not: the name is ten.
      apply(carryIn, carried, [target, apply(slice, before + text, [-9])])
      if (apply(exec, rootName, [before + text]) || (plain && policyOf && apply(policyOf, trustedTypes, [])) || (page && (hidesTags(text) || leavesTagOpen(text))))
        return void tell(win, `barkui-census-document.${k} declared`)
      return apply(f, target, plain ? [text] : a)
    })
}

/** The census world on `page`, set before the page opens its URL, so it watches from the first frame. `own` is the
    check's own two pages, by identity: `page` and the blank reference page, both opened before the census is set.
    Returns look(part) → what census() names for the part, and look.placement(name) → the placement fails for the
    part (placement.mjs). A page that runs no script of its own (`script` false) gets the census when first asked:
    nothing on it can add a box or write a style attribute later. */
export async function installCensus(page, own, { script = true } = {}) {
  const held = page.context().pages()
  if (own?.length !== 2 || own[0] === own[1] || !own.includes(page) || held.length !== 2 || held.some((p) => !own.includes(p))) throw new Error(NOT_OWN)
  const cdp = await limit(() => page.context().newCDPSession(page), CENSUS_TIMEOUT_MS, 'opening the barkCensus CDP session', page)
  const send = (method, params) => limit(() => cdp.send(method, params), CENSUS_TIMEOUT_MS, `barkCensus ${method}`, page)
  const { frameTree } = await send('Page.getFrameTree')
  const frameId = frameTree.frame.id
  let id = null
  cdp.on('Runtime.executionContextCreated', ({ context: c }) => {
    if (!pageDeadline(page) && c.name === 'barkui-census' && c.auxData?.frameId === frameId) id = c.id
  })
  await send('Runtime.enable')
  // A script to evaluate on a new document runs only for a session with the Page domain on.
  await send('Page.enable')
  const code = (on) => `(${source(census)})(${placementSource(source)}, ${on})`
  await send('Page.addScriptToEvaluateOnNewDocument', { source: code(script), worldName: 'barkui-census' })
  await send('Page.addScriptToEvaluateOnNewDocument', { source: `(${source(tellRoots)})()` })
  const evaluate = async (expression) => {
    const { result, exceptionDetails } = await send('Runtime.evaluate', { expression, contextId: id, returnByValue: true })
    if (exceptionDetails) throw new Error(`the census: ${String(exceptionDetails.exception?.description ?? exceptionDetails.text).split('\n')[0]}`)
    return result.value
  }
  // A page the context makes that is not one of `own` is closed and counted; the next look refuses it by name, once
  // each (docs/PARTS.md "The top layer").
  let others = 0
  page.context().on('page', (p) => {
    if (pageDeadline(page) || own.includes(p)) return
    others++
    p.close().catch(() => {})
  })
  let ready = false
  const ensure = async () => {
    checkPage(page)
    if (!ready && (id === null || !(await evaluate('typeof __barkCensus === "function"').catch(() => {
      checkPage(page)
      return false
    })))) {
      const world = await send('Page.createIsolatedWorld', { frameId, worldName: 'barkui-census-late' })
      id = world.executionContextId
      await evaluate(code(script))
    }
    ready = true
  }
  const look = async (part) => {
    await ensure()
    checkPage(page)
    const opened = Array.from({ length: others }, () => REFUSED.page)
    others = 0
    const names = await evaluate(`__barkCensus(${JSON.stringify(part.name)}, ${JSON.stringify((part.json.layers ?? []).map((l) => l.box))})`)
    return [...opened, ...names.map(said)]
  }
  look.placement = async (name) => {
    await ensure()
    return [...(await evaluate(`__barkPlacement(${JSON.stringify(name)})`)), ...(await shadowAbove(name))]
  }
  /** Each element that holds a stage of the part and hosts a shadow root, of any mode and however it was made: asked
      of the browser's own tree, at the look, element by element. A holder the browser gives no answer for fails. */
  const shadowAbove = async (name) => {
    const objectGroup = 'barkui-holders'
    const t0 = Date.now()
    const ask = (method, params) => limit(() => cdp.send(method, params), HOLDER_TIMEOUT_MS, `reading census holders with ${method}`, page)
    const fails = []
    try {
      const { result, exceptionDetails } = await ask('Runtime.evaluate', { expression: `__barkHolders(${JSON.stringify(name)})`, contextId: id, objectGroup })
      if (exceptionDetails || !result?.objectId) throw new Error('the census did not list them')
      const { result: items } = await ask('Runtime.getProperties', { objectId: result.objectId, ownProperties: true })
      const at = new Map(items.filter((p) => /^\d+$/.test(p.name)).map((p) => [Number(p.name), p.value]))
      for (let i = 0; at.has(i); i += 2) {
        const who = String(at.get(i + 1)?.value ?? `holder ${i / 2 + 1}`)
        holderReads.holders++
        try {
          const objectId = at.get(i)?.objectId
          if (!objectId) throw new Error('no element')
          const { node } = await ask('DOM.describeNode', { objectId, depth: 0 })
          if (!node) throw new Error('no node')
          if (node.shadowRoots?.length) fails.push(SHADOW_ABOVE(who))
        } catch (e) {
          checkPage(page)
          fails.push(HOLDER_UNREAD(who, e.message))
        }
      }
    } catch (e) {
      checkPage(page)
      fails.push(HOLDERS_UNLISTED(name, e.message))
    } finally {
      if (!pageDeadline(page)) {
        await limit(() => cdp.send('Runtime.releaseObjectGroup', { objectGroup }).catch(() => {}), HOLDER_TIMEOUT_MS, 'releasing the census holders with Runtime.releaseObjectGroup', page)
        checkPage(page)
        holderReads.looks++
        holderReads.ms += Date.now() - t0
      }
    }
    return fails
  }
  return look
}

/** After real input (a Tab stop, a driven state, a press step, a layer's input), the fails for what no layer
    names: each box open in the top layer now, and each element that can open there that the census has seen. */
export async function unnamedNow(page, part) {
  const t0 = Date.now()
  try {
    const open = await page.barkCheck(([n, b]) => window.__barkCheck.unnamed(document.querySelector(`[data-part="${n}"]`), b), [part.name, (part.json.layers ?? []).map((l) => l.box)])
    const can = page.barkCensus ? await page.barkCensus(part) : []
    return [...open.map(UNNAMED), ...can]
  } finally {
    if (!pageDeadline(page)) {
      looks.n++
      looks.ms += Date.now() - t0
    }
  }
}
/** How many of those looks this process made, and how long they took: the selftest prints what they cost. */
export const looks = { n: 0, ms: 0 }
/** What asking the browser about the holders of stages cost, over a process: looks, holders read, and ms. */
export const holderReads = { looks: 0, holders: 0, ms: 0 }
export const holderSentence = () => `placement: ${holderReads.looks} looks asked the browser about ${holderReads.holders} holders of a stage, in ${(holderReads.ms / 1000).toFixed(1)} s`
/** The fail for a layer whose box is not open once its "open" input settles. */
export const LATE = (name) => `${name} is not open in the top layer once its "open" input settles: it opened later than the check waits, or not at all; a layer opens at once on its input`

const isOpen = (page, part, box) => page.barkCheck(([n, s, top]) => !!document.querySelector(`[data-part="${n}"] ${s}`)?.matches(top), [part.name, box, ':popover-open, :modal'])

/** Each of the part's layers opened by its own input, read by `read` while open, then closed by its input. The
    fails of each, with what opening or closing did not do; `read(layer)` returns the fails of that reading. */
export async function eachLayer(page, part, read) {
  const fails = []
  for (const layer of part.json.layers ?? []) {
    const name = `the layer ${layer.box}`
    await withPageCleanup(page, async () => {
      try {
        await drive(page, part, layer.open, `opening ${name}`)
        for (const f of await unnamedNow(page, part)) fails.push(`after opening ${name}: ${f}`)
        if (!(await isOpen(page, part, layer.box))) {
          fails.push(LATE(name))
          return
        }
        fails.push(...(await read(layer)))
      } catch (e) {
        checkPage(page)
        fails.push(String(e.message).split('\n')[0])
      }
    }, async () => {
      try {
        await drive(page, part, layer.close, `closing ${name}`)
        if (await isOpen(page, part, layer.box)) fails.push(`${name} is still open after its "close" input`)
        for (const f of await unnamedNow(page, part)) fails.push(`after closing ${name}: ${f}`)
      } catch (e) {
        checkPage(page)
        fails.push(String(e.message).split('\n')[0])
      }
    })
  }
  return fails
}
