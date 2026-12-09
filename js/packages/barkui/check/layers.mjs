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
//   element it sees arrive is read with its open shadow root, so a host that arrives carrying one (parsed by
//   setHTMLUnsafe or parseHTMLUnsafe, cloned, adopted) is read on arrival. A root comes to exist on a host already
//   in the page in these ways only, each seen at once or refused by name:
//   - a script calls attachShadow: a hook set in the page before any of its script tells the census at once,
//     wherever the host stands (tellRoots, below; the page cannot take it away);
//   - the parser meets a declared root while it parses example.html: refused as the part is read (build/parts.mjs);
//   - markup is written into the parsed document (document.write, writeln or open): refused by name (tellRoots);
//   - another window attaches one with its own attachShadow: every frame in the page and window.open are refused
//     by name, and the part's context holds the check's own two pages and no other: any other page is refused by
//     name.
//   setHTMLUnsafe parses new hosts off-document so the census can watch their roots before custom elements run.
//   A declaration at the top of a fragment ordinarily stays a template. If parsing attaches it to the context host
//   or the target uses a scoped registry, the census reads the parsed roots before parsing against the live target.
// - A box open in the top layer that no layer names fails at every moment the check judges or drives the part: each
//   reading, each Tab stop of the focus walk, each press step, each driven state, and each layer's open and close.
// A layer's box opens at once on its input: one not open once its input settles fails by name, so a box that opens
// late (a tooltip with a delay) cannot pass as named. The one limit: a box the page never holds while the check has
// it open, up to the check's last look (one made only after an input the check never gives), or one only inside a
// closed shadow root, is not seen.
import { click, launch, pointTo, press } from './acts.mjs'
import { limit } from './limit.mjs'
import { HOLDER_UNREAD, HOLDERS_UNLISTED, placementSource, SHADOW_ABOVE } from './placement.mjs'
import { source } from './probes.mjs'

const STEP_MS = 5000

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
  /** Keeps the page as drawn behind the open boxes; state.under(el) is then its colour where el stands (the middle
      of the samples across its box), and null outside the capture. `null` forgets it. */
  const under = async (png, clip, scale) => {
    unseen = []
    if (!png) return void (h.state.under = null)
    const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0))
    const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }))
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height)
    const g = canvas.getContext('2d', { willReadFrequently: true })
    g.drawImage(bitmap, 0, 0)
    const { data } = g.getImageData(0, 0, bitmap.width, bitmap.height)
    h.state.under = (el) => {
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
  /** No capture behind the open boxes, as nothing in them stands on it (seeThrough, probes.mjs): a ground read from
      it all the same reads as no colour, as with no capture, and is noted by its element; unseenUnder() names each. */
  const skipUnder = () => {
    unseen = []
    h.state.under = (el) => (unseen.push(h.describe(el)), null)
  }
  const unseenUnder = () => [...new Set(unseen)]
  Object.assign(h, { layers, unnamed, behind, hideLayers, layersHidden, under, skipUnder, unseenUnder })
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
  await page.barkCheck(() => window.__barkCheck.settle())
}

/** The fail for a box open in the top layer that no layer names, the same at every judged moment. */
export const UNNAMED = (at) => `${at} is open in the top layer during the reading, and no layer in part.json names it`
/** The fail for an element that can enter the top layer and that no layer names, open or not. */
export const UNNAMED_CAN = (at) => `${at} can open in the top layer (a dialog, or it carries popover), and no layer in part.json names it`
/** The fail for a frame anywhere in the page: another window, whose attachShadow and boxes the census does not watch. */
export const FRAME = (at) => `${at} is a frame, another window in the page, which the check does not watch; a part makes none`
/** The fail for a call the page's world refuses (tellRoots): the call, and why. */
export const REFUSED = {
  'window.open': 'the page called window.open, which the check refuses: another window, which the check does not watch',
  'document.write': 'the page called document.write after it was parsed, which the check refuses: it starts the document again, and the check\'s watch with it',
  'document.writeln': 'the page called document.writeln after it was parsed, which the check refuses: it starts the document again, and the check\'s watch with it',
  'document.open': 'the page called document.open, which the check refuses: it starts the document again, and the check\'s watch with it',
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

/** Build fragment contexts and copies with the same namespace, prefix, and local name as the DOM. */
function fragmentElements() {
  const apply = Reflect.apply
  const { createElement, createElementNS } = Document.prototype
  const { includes } = String.prototype
  const htmlNS = 'http://www.w3.org/1999/xhtml'
  return (doc, ns, name, prefix = null, options) => {
    if (ns !== htmlNS || prefix !== null) {
      return apply(createElementNS, doc, [ns, prefix === null ? name : prefix + ':' + name, options])
    }
    // The HTML parser accepts literal colons in local names. The namespace API splits them into a prefix and name.
    if (!apply(includes, name, [':'])) {
      try {
        return apply(createElementNS, doc, [ns, name, options])
      } catch (error) {
        if (error.name !== 'InvalidCharacterError') throw error
      }
    }
    return apply(createElement, doc, [name, options])
  }
}

/** Runs in the census world from the page's first frame (it is serialised): it notes every element that can enter
    the top layer, with the part whose stage held it when it was seen (null outside every stage), in the document and
    in each open shadow root, as it arrives or gains popover, and watches each open root from the moment
    attachShadow makes it (told by tellRoots). It also notes every frame (another window), and each call tellRoots
    refuses. __barkCensus(part, boxes) tells, once per page, each one seen for that part or outside every stage that
    none of the part's layers selects. `placement` (placement.mjs placementSource) watches each document and open
    root the census watches; __barkPlacement(part) is its fails for the part. docs/PARTS.md "Placement" says what
    is read and when. `script` is false on a page with no script. */
function census(placement, script, fragmentElements) {
  const fragmentElement = fragmentElements()
  const CAN = 'dialog, [popover]'
  const FRAMES = 'iframe, frame, object, embed, fencedframe'
  const seen = new Map()
  const told = new Set()
  const roots = new WeakSet()
  const live = {
    parent: (n) => n.parentNode,
    children: (n) => n.children ?? [],
    attribute: (n, name) => n?.getAttribute?.(name) ?? null,
    connected: (n) => n.isConnected,
  }
  const up = (n, dom) => n instanceof ShadowRoot ? n.host : dom.parent(n)
  const owner = (n, dom) => {
    for (let e = n; e; e = up(e, dom)) {
      const part = dom.attribute(e, 'data-part')
      if (part) return part
    }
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
      ...live,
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
  function take(n, dom = live, snapshot = false) {
    if (!n || (n.nodeType !== 1 && n.nodeType !== 11)) return
    if (n instanceof ShadowRoot) {
      if (n.mode !== 'open') return
      if (snapshot) placed.scanShadowStyles(n, dom)
      else if (!roots.has(n)) {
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
        if (e.matches(CAN) && !seen.has(e)) seen.set(e, { of: owner(e, dom), kind: 'can', snapshot })
        if (e.matches(FRAMES) && !seen.has(e)) seen.set(e, { of: owner(e, dom), kind: 'frame', snapshot })
        const root = e.shadowRoot
        if (root && (dom !== live || !roots.has(root))) take(root, dom, snapshot)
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
  const watchParsedRoots = (tree) => {
    for (const el of tree.querySelectorAll('*')) {
      const root = el.shadowRoot
      if (root) {
        watch(root)
        watchParsedRoots(root)
      }
    }
  }
  addEventListener('barkui-parsed-roots', (e) => {
    const tree = e.relatedTarget
    if (tree instanceof Element || tree instanceof ShadowRoot) watchParsedRoots(tree)
  }, true)
  const readParsedShadow = (tree, target, ancestry = live) => {
    if (!(tree instanceof Element || tree instanceof ShadowRoot) ||
        !(target instanceof Element || target instanceof ShadowRoot) || tree.ownerDocument === document) return
    // Read the snapshot in the live host's stage. The parsed copy itself will never enter the document.
    const context = tree instanceof ShadowRoot ? tree.host : tree
    const dom = { ...ancestry, parent: (node) => node === context ? target : ancestry.parent(node) }
    if (tree instanceof ShadowRoot) take(tree, dom, true)
    else {
      if (tree.shadowRoot) take(tree.shadowRoot, dom, true)
      for (const el of tree.querySelectorAll('*')) if (el.shadowRoot) take(el.shadowRoot, dom, true)
    }
  }
  addEventListener('barkui-parsed-shadow', (e) => readParsedShadow(e.relatedTarget, e.composedPath()[0]), true)
  const pendingParses = new WeakMap()
  addEventListener('barkui-live-parse', (e) => {
    const tree = e.relatedTarget
    const target = e.composedPath()[0]
    if (!(tree instanceof Node) || tree.ownerDocument === document) return
    e.stopImmediatePropagation()
    // A policy may detach the receiver after the options have already supplied its ancestry.
    if (!(target instanceof Element || target instanceof ShadowRoot)) {
      pendingParses.delete(tree)
      return
    }
    const ancestors = new Map()
    for (let n = target; n; n = up(n, live)) {
      const attrs = new Map(['data-part', 'type', 'data-orientation'].map((name) => [name, live.attribute(n, name)]))
      ancestors.set(n, { attrs, parent: live.parent(n) })
    }
    pendingParses.set(tree, { target, ancestry: {
      ...live,
      parent: (node) => ancestors.has(node) ? ancestors.get(node).parent : live.parent(node),
      attribute: (node, name) => ancestors.get(node)?.attrs.has(name) ? ancestors.get(node).attrs.get(name) : live.attribute(node, name),
    } })
  }, true)
  const deferred = new Map()
  let nextParse = 0
  addEventListener('barkui-live-parsed', (e) => {
    const tree = e.relatedTarget
    const pending = pendingParses.get(tree)
    if (!pending) return
    e.stopImmediatePropagation()
    pendingParses.delete(tree)
    const request = JSON.parse(tree.textContent)
    tree.textContent = ''
    deferred.set(++nextParse, { tree, request, ...pending })
  }, true)
  globalThis.__barkPendingParses = () => [...deferred].map(([id, { request }]) => [id, request])
  globalThis.__barkReadParse = (id, nodes) => {
    try {
      if (!nodes) return
      const { tree, target, ancestry } = deferred.get(id)
      const doc = tree.ownerDocument
      const parents = [tree]
      for (const [parent, ns, name, data, prefix] of nodes) {
        const host = parents[parent]
        let node
        if (ns) {
          node = fragmentElement(doc, ns, name, prefix)
          for (const [attrNS, key, value] of data) {
            try {
              if (attrNS === null) node.setAttribute(key, value)
              else node.setAttributeNS(attrNS, key, value)
            } catch (error) {
              // The HTML tokenizer accepts names such as =marker that the attribute APIs reject.
              if (error.name !== 'InvalidCharacterError') throw error
            }
          }
          host.appendChild(node)
        } else if (name === '#text') {
          node = doc.createTextNode(data)
          host.appendChild(node)
        } else {
          node = host.attachShadow({ mode: 'open' })
        }
        parents.push(node)
      }
      readParsedShadow(tree, target, ancestry)
    } finally {
      deferred.delete(id)
    }
  }
  const takeConnected = (target) => {
    records(mo.takeRecords())
    if (target?.isConnected && target.ownerDocument === document) take(target)
  }
  addEventListener('barkui-census-roots', (e) => takeConnected(e.relatedTarget), true)
  // The host, at once inside attachShadow, before the page can put anything in its new root.
  addEventListener('barkui-census-root', (e) => takeConnected(e.composedPath()[0]), true)
  for (const at of ['window.open', 'document.write', 'document.writeln', 'document.open'])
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
    const namesSnapshot = (el) => {
      if (!stage || !boxes.length) return false
      // A parsed box may have moved out of its shadow root and into the stage, alone or inside any of its parsed
      // ancestors: try the stage over each tail of the box's ancestry in its root.
      const chain = []
      for (let e = el.parentNode; e instanceof Element; e = e.parentNode) chain.unshift(e)
      for (let i = 0; i <= chain.length; i++) {
        const scope = el.ownerDocument.importNode(stage, false)
        let at = scope
        for (const e of chain.slice(i)) at = at.appendChild(e.cloneNode(false))
        const copy = at.appendChild(el.cloneNode(true))
        if (boxes.some((s) => scope.querySelector(s) === copy)) return true
      }
      return false
    }
    const out = []
    const copies = []
    for (const [el, { of, kind, snapshot }] of seen) {
      if (told.has(el) || (of !== null && of !== part) || named.has(el)) continue
      if (kind === 'can' && !el.isConnected && of === part &&
          (snapshot ? namesSnapshot(el) : boxes.some((s) => el.matches(s)))) continue
      told.add(el)
      const finding = { kind, at: kind === 'call' ? el : describe(el) }
      if (snapshot) copies.push(finding)
      else out.push(finding)
    }
    // A fallback snapshot covers boxes lost during native parsing. A box seen alive already has a finding.
    if (copies.length) {
      const key = ({ kind, at }) => JSON.stringify([kind, at])
      const reported = new Set(out.map(key))
      for (const copy of copies) {
        const name = key(copy)
        if (!reported.has(name)) out.push(copy)
        reported.add(name)
      }
    }
    return out
  }
}

/** Runs in the page's own world before any of its script, in this window and in every frame (it is serialised).
    attachShadow tells the census each host the moment its root exists, by an event the census hears first. What
    would put a window or a document out of the census's sight is refused and told by name instead: window.open, and
    document.open, write and writeln once the document is parsed (while it is parsing, written markup is parsed like
    the rest). Attribute mutations bring a style attribute up to date before replacing or removing it. Chromium
    serialises writes through el.style or attributeStyleMap on read, and placement needs that value in the
    mutation record (placement.mjs). Lifecycle and DOM hooks start observation before custom element reactions
    and mutations can change a freshly parsed root. Mutation hooks also let placement observe detached trees
    before they change. The page cannot remove or replace these hooks. */
function tellRoots(fragmentElements) {
  const fragmentElement = fragmentElements()
  const [apply, define, send, Ev, win, doc] = [Reflect.apply, Object.defineProperty, EventTarget.prototype.dispatchEvent, Event, window, document]
  const { get: read, deleteProperty } = Reflect
  const { getOwnPropertyDescriptor: descriptor, getPrototypeOf, setPrototypeOf, keys, hasOwn, isExtensible } = Object
  const { isPrototypeOf } = Object.prototype
  const { prototype: element } = Element
  const { prototype: shadow } = ShadowRoot
  const getAttr = element.getAttribute
  const { getAttributeNS, setAttribute, removeAttribute, replaceChildren: replaceElementChildren } = element
  const { replaceChildren: replaceFragmentChildren } = DocumentFragment.prototype
  const { createDocumentFragment, createElementNS } = Document.prototype
  const parseQuirks = Document.parseHTML?.bind(Document, '')
  const { createHTMLDocument } = DOMImplementation.prototype
  const [attach, write, writeln, ready] = [Element.prototype.attachShadow, Document.prototype.write, Document.prototype.writeln, descriptor(Document.prototype, 'readyState').get]
  const tell = (target, type) => apply(send, target, [new Ev(type, { bubbles: true, composed: true })])
  const fix = (o, k, value) => define(o, k, { value, writable: false, enumerable: true, configurable: false })
  const { prototype: node } = Node
  const { appendChild, removeChild } = node
  const getRootNodeFn = node.getRootNode
  const { get: firstChildOf } = descriptor(node, 'firstChild')
  const moveChildren = (source, target) => {
    for (let child = apply(firstChildOf, source, []); child; child = apply(firstChildOf, source, [])) {
      apply(appendChild, target, [child])
    }
  }
  const { get: hostOf } = descriptor(shadow, 'host')
  const { get: shadowOf } = descriptor(element, 'shadowRoot')
  const { get: namespaceOf } = descriptor(element, 'namespaceURI')
  const { get: localNameOf } = descriptor(element, 'localName')
  const globalRegistry = win.customElements
  const { trustedTypes, TrustedTypePolicyFactory, TrustedHTML, Sanitizer, TrustedHTMLParserOptions, Proxy: NativeProxy } = win
  const isTrustedHTML = trustedTypes?.isHTML
  const trustedHTMLString = TrustedHTML?.prototype.toString
  const createPolicy = TrustedTypePolicyFactory?.prototype.createPolicy
  const sanitizerGet = Sanitizer?.prototype.get
  const ownSanitizerConfig = (value) => {
    if (!value || typeof value !== 'object') return value
    setPrototypeOf(value, null)
    const names = keys(value)
    for (let i = 0; i < names.length; i++) ownSanitizerConfig(value[names[i]])
    return value
  }
  const isObject = (value) => value !== null && (typeof value === 'object' || typeof value === 'function')
  const NativeTypeError = TypeError
  const { startsWith, slice } = String.prototype
  const snapshotDictionary = (value, member) => new NativeProxy({ __proto__: null }, {
    get(cache, key) {
      if (!(key in cache)) cache[key] = member(key, read(value, key))
      return cache[key]
    },
  })
  const invalidSanitizer = { __proto__: null, elements: [], removeElements: [] }
  const sanitizerProperty = "Failed to read the 'sanitizer' property from 'SetHTMLUnsafeOptions': "
  // Web IDL includes the outer property read in the constructor's exception context.
  const constructorPrefix = "Failed to construct 'Sanitizer': " + sanitizerProperty
  const normalizeSanitizer = (value, receiver) => {
    if (!isObject(value)) return value
    try {
      apply(sanitizerGet, value, [])
      return value
    } catch {
      // Chromium converts the dictionary, including sequences and strings, only once for both parses.
      try {
        return new Sanitizer(value)
      } catch (error) {
        let ownMessage
        try {
          if (apply(isPrototypeOf, NativeTypeError.prototype, [error])) ownMessage = descriptor(error, 'message')
        } catch {
          // Inspecting a caller's exception can itself throw through a proxy.
          throw error
        }
        if (!ownMessage || !hasOwn(ownMessage, 'value') || typeof ownMessage.value !== 'string' ||
            !apply(startsWith, ownMessage.value, [constructorPrefix])) throw error
        const message = apply(slice, ownMessage.value, [constructorPrefix.length])
        // Let the sink reject incompatible members at its usual validation step.
        if (message === 'Invalid Sanitizer configuration.') return invalidSanitizer
        throw new NativeTypeError(`Failed to execute 'setHTMLUnsafe' on '${receiver}': ` + sanitizerProperty + message)
      }
    }
  }
  let htmlPass
  const policyMember = (key, callback) => {
    if (key !== 'createHTML' || typeof callback !== 'function') return callback
    return (...args) => {
      const pass = htmlPass
      if (!pass || args[0] !== pass.input || args[1] !== 'TrustedHTML' || args[2] !== pass.sink) {
        return apply(callback, undefined, args)
      }
      // A replay follows a successful first parse, including when report-only CSP allowed the input.
      htmlPass = undefined
      if ('html' in pass) return pass.html ?? pass.input
      const html = apply(callback, undefined, args)
      pass.html = html === null || html === undefined ? html : `${html}`
      pass.afterPolicy?.()
      return pass.html
    }
  }
  if (TrustedTypePolicyFactory) {
    const factory = TrustedTypePolicyFactory.prototype
    fix(factory, 'createPolicy', new NativeProxy(createPolicy, {
      apply(method, receiver, args) {
        const [name, options] = args
        if (receiver === trustedTypes && isObject(options) && (name === 'default' || isObject(name))) {
          args[0] = `${name}`
          if (args[0] === 'default') args[1] = snapshotDictionary(options, policyMember)
        }
        return apply(method, receiver, args)
      },
    }))
  }
  const parseHTML = (parse, target, args, pass) => {
    const prior = htmlPass
    htmlPass = pass
    try {
      return apply(parse, target, args)
    } finally {
      htmlPass = prior
    }
  }
  const { get: connected } = descriptor(node, 'isConnected')
  const { get: ownerDocOf } = descriptor(node, 'ownerDocument')
  const { get: getParent } = descriptor(node, 'parentNode')
  const { get: nodeTypeOf } = descriptor(node, 'nodeType')
  const { get: ownerElementOf } = descriptor(Attr.prototype, 'ownerElement')
  const { set: setText } = descriptor(node, 'textContent')
  const { get: documentElementOf } = descriptor(Document.prototype, 'documentElement')
  const { get: compatModeOf } = descriptor(Document.prototype, 'compatMode')
  const { get: implementationOf } = descriptor(Document.prototype, 'implementation')
  const htmlNS = 'http://www.w3.org/1999/xhtml'
  const openRoot = { __proto__: null, mode: 'open' }
  const stringify = JSON.stringify
  const defaultPolicy = TrustedTypePolicyFactory && descriptor(TrustedTypePolicyFactory.prototype, 'defaultPolicy').get
  const frameOwner = win.frameElement
  const scriptsAllowed = !(frameOwner?.localName === 'iframe' && apply(getAttr, frameOwner, ['sandbox']) !== null) ||
    frameOwner.sandbox.contains('allow-scripts')
  const parentOf = (el) => apply(getParent, el, [])
  const inDoc = (el) => !!el && apply(connected, el, []) && apply(ownerDocOf, el, []) === doc
  const isShadowRoot = (root) => apply(isPrototypeOf, shadow, [root])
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
  const ensureNodeRoot = (value) => {
    let root
    try {
      root = apply(getRootNodeFn, value, [])
    } catch {
      return // Leave non-nodes and invalid receivers to the native operation.
    }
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
  const watching = (prototype, method, before, after) => function (...args) {
    let receiver
    try {
      receiver = apply(isPrototypeOf, prototype, [this])
    } catch {
      // Leave a receiver with a throwing proxy trap to the native method.
    }
    if (!receiver) return apply(method, this, args)
    const parent = before(this, args)
    const result = apply(method, this, args)
    if (after) after(this, args, parent, result)
    return result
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
  const watchRootAccessor = (prototype, name, after) => {
    const accessor = descriptor(prototype, name)
    if (!accessor) return
    if (accessor.get) accessor.get = watching(prototype, accessor.get, ensureShadowRoot, after)
    if (accessor.set) accessor.set = watching(prototype, accessor.set, ensureShadowRoot)
    define(prototype, name, { ...accessor, configurable: false })
  }
  const { get: ownerOf, set: setOwner } = WeakMap.prototype
  const { prototype: registry } = CustomElementRegistry
  const defineElement = registry.define
  const getDefinition = registry.get
  const shadowDisabled = new WeakMap()
  let readDefining
  const disabledIn = (registry) => {
    readDefining?.()
    return shadowDisabled.get(registry) ?? []
  }
  const canAttach = (host) => {
    try {
      apply(attach, host, [openRoot])
      return true
    } catch {
      return false
    }
  }
  // An unupgraded element can ask Chromium about the registered feature without reading the constructor again.
  const register = (registry, args) => {
    if (args.length < 2 || typeof args[0] === 'symbol') return apply(defineElement, registry, args)
    const input = args[0]
    let name, base, probe
    const prepare = () => {
      probe = null
      // Chromium's scoped fragment parser does not use customized built-in definitions.
      if (base !== undefined && registry !== globalRegistry) return
      if (apply(getDefinition, registry, [name])) return
      try {
        const options = base === undefined ? { __proto__: null, customElementRegistry: registry } : { __proto__: null, is: name }
        probe = apply(createElementNS, doc, [htmlNS, base ?? name, options])
      } catch {
        // The native definition validates the name and any built-in element it extends.
      }
    }
    args[0] = {
      __proto__: null,
      toString() {
        name = `${input}`
        prepare()
        return name
      },
    }
    if (isObject(args[2])) {
      args[2] = snapshotDictionary(args[2], (key, value) => {
        if (key !== 'extends' || value === undefined || typeof value === 'symbol') return value
        return {
          __proto__: null,
          toString() {
            base = `${value}`
            prepare()
            return base
          },
        }
      })
    }
    const capture = () => {
      if (!probe || apply(getDefinition, registry, [name]) !== args[1]) return
      const host = probe
      probe = null
      if ((base === undefined || canAttach(apply(createElementNS, doc, [htmlNS, base]))) && !canAttach(host)) {
        shadowDisabled.set(registry, [...(shadowDisabled.get(registry) ?? []), [name, base ?? null]])
      }
    }
    // A constructor or connected callback can parse markup before native define returns.
    const previous = readDefining
    readDefining = () => {
      previous?.()
      capture()
    }
    try {
      return apply(defineElement, registry, args)
    } finally {
      readDefining = previous
      capture()
    }
  }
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
    if (!prototype || (typeof prototype !== 'object' && typeof prototype !== 'function')) return register(this, args)
    const parent = getPrototypeOf(prototype)
    const callbacks = []
    const extensible = isExtensible(prototype)
    for (const name of lifecycle) {
      if (!(name in prototype)) continue
      const own = descriptor(prototype, name)
      if (own ? !own.configurable : !extensible) return register(this, args)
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
      return register(this, args)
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
  // A frozen callback can reach a parsed shadow tree through traversal and mutate it through a native indexed setter.
  // Start observation on the read. The cached getRootNode keeps light DOM reads out of the census.
  for (const name of ['parentNode', 'parentElement', 'childNodes', 'firstChild', 'lastChild', 'nextSibling', 'previousSibling']) {
    watchRootAccessor(node, name)
  }
  watchMethods(node, ['getRootNode'], ensureShadowRoot)
  for (const prototype of [element, DocumentFragment.prototype]) {
    for (const name of ['children', 'firstElementChild', 'lastElementChild']) watchRootAccessor(prototype, name)
    watchMethods(prototype, ['querySelector', 'querySelectorAll'], ensureShadowRoot)
  }
  for (const name of ['nextElementSibling', 'previousElementSibling']) watchRootAccessor(element, name)
  watchMethods(element, ['closest', 'getElementsByTagName', 'getElementsByTagNameNS', 'getElementsByClassName'], ensureShadowRoot)
  watchMethods(shadow, ['getElementById'], ensureShadowRoot)
  const watchNamedItem = (prototype) => {
    const method = prototype.namedItem
    const item = NodeList.prototype.item
    fix(prototype, 'namedItem', function (...args) {
      const found = apply(method, this, args)
      if (found instanceof RadioNodeList) ensureNodeRoot(apply(item, found, [0]))
      else if (found) ensureShadowRoot(found)
      return found
    })
  }
  watchNamedItem(HTMLCollection.prototype)
  watchNamedItem(HTMLFormControlsCollection.prototype)
  watchRootAccessor(HTMLFormElement.prototype, 'elements')
  for (const type of [HTMLInputElement, HTMLSelectElement, HTMLButtonElement, HTMLTextAreaElement,
    HTMLFieldSetElement, HTMLObjectElement, HTMLOutputElement, HTMLLabelElement]) {
    watchRootAccessor(type.prototype, 'form')
  }
  watchRootAccessor(HTMLLabelElement.prototype, 'control')
  watchRootAccessor(HTMLTableElement.prototype, 'rows')
  watchRootAccessor(HTMLTableElement.prototype, 'tBodies')
  const watchSlot = (_el, _args, _parent, slot) => {
    if (slot) ensureShadowRoot(slot)
  }
  watchRootAccessor(element, 'assignedSlot', watchSlot)
  watchRootAccessor(Text.prototype, 'assignedSlot', watchSlot)
  watchMethods(HTMLSlotElement.prototype, ['assignedNodes', 'assignedElements'], ensureShadowRoot)
  watchMethods(Document.prototype, ['createTreeWalker', 'createNodeIterator'], (_doc, [root]) => ensureNodeRoot(root))
  watchGetter(element, 'shadowRoot', watchShadowOnce)
  watchGetter(ElementInternals.prototype, 'shadowRoot', (root) => {
    if (root.mode === 'open') watchShadowOnce(root)
  })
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
  const { exec: match } = RegExp.prototype
  const shadowDeclaration = /shadowrootmode/i
  const noscriptTag = /<noscript[\s/>]/i
  for (const prototype of [element, shadow]) {
    watchSetter(prototype, 'innerHTML', watchParent, watchRoots)
    watchMethods(prototype, ['setHTML'], watchParent, watchRoots)
    const parse = prototype.setHTMLUnsafe
    const registryOf = descriptor(prototype, 'customElementRegistry')?.get
    if (!parse) continue
    fix(prototype, 'setHTMLUnsafe', watching(prototype, function (...args) {
      if (!args.length || !inDoc(this) || this instanceof HTMLTemplateElement) return parseHTML(parse, this, args)
      const [markup, options] = args
      if (typeof markup === 'symbol' || (Sanitizer && options != null && !isObject(options))) {
        return parseHTML(parse, this, args)
      }
      // Replay the same arguments if the fragment needs the live parser. Preserve the TrustedHTML brand.
      const trusted = isTrustedHTML && apply(isTrustedHTML, trustedTypes, [markup])
      if (!trusted) args[0] = `${markup}`
      const inShadow = prototype === shadow
      const receiver = inShadow ? 'ShadowRoot' : 'Element'
      const dictionaryOptions = Sanitizer && isObject(options) &&
        !(TrustedHTMLParserOptions && apply(isPrototypeOf, TrustedHTMLParserOptions.prototype, [options]))
      let sanitizer, prepareReplay
      if (dictionaryOptions) {
        args[1] = snapshotDictionary(options, (key, value) => {
          if (key !== 'sanitizer') return value
          sanitizer = normalizeSanitizer(value, receiver)
          prepareReplay?.()
          return sanitizer
        })
      }
      const ctx = inShadow ? apply(hostOf, this, []) : this
      const ns = apply(namespaceOf, ctx, [])
      const name = apply(localNameOf, ctx, [])
      const quirks = apply(compatModeOf, doc, []) === 'BackCompat'
      const makeDocument = () => quirks ? parseQuirks() :
        apply(createHTMLDocument, apply(implementationOf, doc, []), [''])
      const makeTarget = (scratch) => {
        const host = fragmentElement(scratch, ns, name)
        const syncContext = (from = ctx) => {
          // The fragment parser uses the encoding and form ancestry after caller code has run.
          if (ns === 'http://www.w3.org/1998/Math/MathML' && name === 'annotation-xml') {
            const encoding = apply(getAttributeNS, from, [null, 'encoding'])
            if (encoding === null) apply(removeAttribute, host, ['encoding'])
            else apply(setAttribute, host, ['encoding', encoding])
          }
          // The context itself supplies the form when it is an HTML form.
          let form = parentOf(from)
          while (form && (apply(nodeTypeOf, form, []) !== 1 ||
            apply(namespaceOf, form, []) !== htmlNS || apply(localNameOf, form, []) !== 'form')) {
            form = parentOf(form)
          }
          const inertForm = parentOf(host)
          if (form && !inertForm) {
            apply(appendChild, apply(createElementNS, scratch, [htmlNS, 'form']), [host])
          } else if (!form && inertForm) {
            apply(removeChild, inertForm, [host])
          }
        }
        return { target: inShadow ? apply(attach, host, [openRoot]) : host, syncContext }
      }
      const pass = trusted ? undefined : {
        __proto__: null, input: args[0], sink: `${receiver} setHTMLUnsafe`,
      }
      const htmlString = trusted ? apply(trustedHTMLString, args[0], []) : null
      const effectiveHTML = () => htmlString ?? pass.html ?? pass.input
      // The live document supplies scripting and the receiver's registry. A declarative root can
      // use the document registry even when the detached parser's host has a scoped registry.
      const registry = () => registryOf ? apply(registryOf, this, []) : globalRegistry
      const scoped = registry() !== globalRegistry
      const mayChangeHTML = pass && defaultPolicy && apply(defaultPolicy, trustedTypes, [])
      const hasNoscript = ns === htmlNS && name === 'noscript' || apply(match, noscriptTag, [effectiveHTML()])
      const needsRegistry = apply(match, shadowDeclaration, [effectiveHTML()]) &&
        (dictionaryOptions || disabledIn(globalRegistry).length)
      if (scoped || (scriptsAllowed && (hasNoscript || mayChangeHTML || needsRegistry))) {
        let replayTarget
        let replaySanitizer
        let globalShadowDisabled, scopedShadowDisabled
        prepareReplay = () => {
          replayTarget ??= makeTarget(makeDocument())
          replayTarget.syncContext()
          const current = registry()
          globalShadowDisabled = disabledIn(globalRegistry)
          scopedShadowDisabled = current === globalRegistry ? undefined : current ? disabledIn(current) : null
          // Capture the sanitizer before constructors or callbacks can reconfigure it.
          replaySanitizer = isObject(sanitizer) && sanitizer !== invalidSanitizer
            ? ownSanitizerConfig(apply(sanitizerGet, sanitizer, [])) : sanitizer
          const event = new ParentEvent('barkui-live-parse', { composed: true, relatedTarget: replayTarget.target })
          apply(send, inDoc(this) ? this : win, [event])
        }
        // Chromium reads the dictionary before Trusted Types. Either can move the receiver before insertion.
        if (pass) pass.afterPolicy = prepareReplay
        if (!dictionaryOptions) prepareReplay()
        const result = parseHTML(parse, this, args, pass)
        const html = effectiveHTML()
        if (inShadow || apply(match, shadowDeclaration, [html])) {
          const tree = replayTarget.target
          const host = inShadow ? apply(hostOf, tree, []) : tree
          const request = {
            __proto__: null, html, ns, name, inShadow, quirks, scripted: scriptsAllowed,
            form: !!parentOf(host), encoding: apply(getAttributeNS, host, [null, 'encoding']),
            options: args.length > 1, sanitizer: replaySanitizer,
            globalShadowDisabled, scopedShadowDisabled,
          }
          apply(setText, tree, [stringify(request)])
          tellParent(tree, 'barkui-live-parsed')
        }
        return result
      }
      const { target: inertTarget, syncContext } = makeTarget(makeDocument())
      prepareReplay = syncContext
      if (pass) pass.afterPolicy = syncContext
      if (!dictionaryOptions) syncContext()
      parseHTML(parse, inertTarget, args, pass)
      if (!inShadow && apply(shadowOf, inertTarget, [])) {
        const event = new ParentEvent('barkui-parsed-shadow', { composed: true, relatedTarget: inertTarget })
        apply(send, this, [event])
        return parseHTML(parse, this, args, pass)
      }
      // Start both observers before adoption and insertion can run constructors or lifecycle callbacks.
      tellParent(inertTarget, 'barkui-parsed-roots')
      const replace = inShadow ? replaceFragmentChildren : replaceElementChildren
      const fragment = apply(createDocumentFragment, apply(ownerDocOf, inertTarget, []), [])
      moveChildren(inertTarget, fragment)
      return apply(replace, this, [fragment])
    }, watchParent, watchRoots))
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
  for (const [k, f] of [['write', write], ['writeln', writeln]])
    fix(Document.prototype, k, function (...a) {
      if (this !== doc || apply(ready, doc, []) === 'loading') return apply(f, this, a)
      tell(win, `barkui-census-document.${k}`)
    })
}

// The scratch page supplies the parser's scripting flag and the definitions that disable shadow roots.
// The caller's sink already handled Trusted Types and its callbacks.
function parseSnapshot(fragmentElements, request) {
  const {
    html, ns, name, inShadow, quirks, scripted, form, encoding, options, sanitizer,
    globalShadowDisabled, scopedShadowDisabled,
  } = request
  const htmlNS = 'http://www.w3.org/1999/xhtml'
  const doc = scripted ? document : quirks ? Document.parseHTML('') : document.implementation.createHTMLDocument('')
  const define = (registry, definitions) => {
    for (const [tag, base] of definitions) {
      if (registry.get(tag)) continue
      const Parent = base === null ? HTMLElement : document.createElement(base).constructor
      const NoShadow = class extends Parent { static disabledFeatures = ['shadow'] }
      registry.define(tag, NoShadow, base === null ? undefined : { extends: base })
    }
  }
  let registry
  if (scripted) {
    define(customElements, globalShadowDisabled)
    registry = scopedShadowDisabled === undefined ? customElements :
      scopedShadowDisabled === null ? null : new CustomElementRegistry()
    if (scopedShadowDisabled) define(registry, scopedShadowDisabled)
  }
  const host = fragmentElements()(doc, ns, name, null, { customElementRegistry: inShadow ? null : registry })
  if (encoding !== null) host.setAttribute('encoding', encoding)
  if (form) doc.createElementNS(htmlNS, 'form').appendChild(host)
  const target = inShadow ? host.attachShadow({ mode: 'open', customElementRegistry: registry }) : host
  // Keep the caller's overload. Chromium decides whether its sanitizer requires an inert document.
  if (options) target.setHTMLUnsafe(html, { sanitizer })
  else target.setHTMLUnsafe(html)

  // Flat parent indexes keep large sibling lists and deeply nested fragments safe to transfer.
  const parents = [target]
  const nodes = []
  for (let i = 0; i < parents.length; i++) {
    const parent = parents[i]
    if (parent.shadowRoot) {
      nodes.push([i, null, '#shadow-root'])
      parents.push(parent.shadowRoot)
    }
    for (const child of parent.childNodes) {
      if (child.nodeType === Node.TEXT_NODE) nodes.push([i, null, '#text', child.data])
      else if (child.nodeType === Node.ELEMENT_NODE) {
        const attrs = Array.from(child.attributes, ({ namespaceURI, name, value }) => [namespaceURI, name, value])
        nodes.push([i, child.namespaceURI, child.localName, attrs, child.prefix])
      } else continue
      parents.push(child)
    }
  }
  return nodes
}

/** The census world on `page`, set before the page opens its URL, so it watches from the first frame. `own` is the
    check's own two pages, by identity: `page` and the blank reference page, both opened before the census is set.
    Returns look(part) → what census() names for the part, and look.placement(name) → the placement fails for the
    part (placement.mjs). A page that runs no script of its own (`script` false) gets the census when first asked:
    nothing on it can add a box or write a style attribute later. */
export async function installCensus(page, own, { script = true } = {}) {
  const held = page.context().pages()
  if (own?.length !== 2 || own[0] === own[1] || !own.includes(page) || held.length !== 2 || held.some((p) => !own.includes(p))) throw new Error(NOT_OWN)
  const cdp = await page.context().newCDPSession(page)
  const { frameTree } = await cdp.send('Page.getFrameTree')
  const frameId = frameTree.frame.id
  let id = null
  cdp.on('Runtime.executionContextCreated', ({ context: c }) => {
    if (c.name === 'barkui-census' && c.auxData?.frameId === frameId) id = c.id
  })
  await cdp.send('Runtime.enable')
  // A script to evaluate on a new document runs only for a session with the Page domain on.
  await cdp.send('Page.enable')
  const createFragmentElement = source(fragmentElements)
  const snapshotParser = source(parseSnapshot)
  const code = (on) => `(${source(census)})(${placementSource(source)}, ${on}, ${createFragmentElement})`
  await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source: `(${source(tellRoots)})(${createFragmentElement})` })
  await cdp.send('Page.addScriptToEvaluateOnNewDocument', { source: code(script), worldName: 'barkui-census' })
  const run = async (expression, contextId = id) => {
    const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', { expression, contextId, returnByValue: true })
    if (exceptionDetails) throw new Error(`the census: ${String(exceptionDetails.exception?.description ?? exceptionDetails.text).split('\n')[0]}`)
    return result.value
  }
  // A page the context makes that is not one of `own` is closed and counted; the next look refuses it by name, once
  // each (docs/PARTS.md "The top layer").
  let others = 0
  page.context().on('page', (p) => {
    if (own.includes(p)) return
    others++
    p.close().catch(() => {})
  })
  let ready = false
  const ensure = async () => {
    if (!ready && (id === null || !(await run('typeof __barkCensus === "function"').catch(() => false)))) {
      id = (await cdp.send('Page.createIsolatedWorld', { frameId, worldName: 'barkui-census-late' })).executionContextId
      await run(code(script))
    }
    ready = true
  }
  // Both readers can run together. Finish applying one batch before either reader takes its result.
  let replaying = Promise.resolve()
  const replay = () => {
    if (!script) return
    const next = replaying.then(async () => {
      const contextId = id
      const pending = await run('__barkPendingParses()', contextId)
      if (!pending.length) return
      const browser = await launch()
      try {
        const scratch = await browser.newPage()
        let settings
        for (const [number, request] of pending) {
          if (id !== contextId) return
          let nodes
          try {
            const nextSettings = JSON.stringify([request.quirks, request.globalShadowDisabled])
            if (settings !== nextSettings) {
              const csp = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'">`
              await scratch.goto('data:text/html,' + encodeURIComponent((request.quirks ? '' : '<!doctype html>') + csp))
              settings = nextSettings
            }
            nodes = await scratch.evaluate(`(${snapshotParser})(${createFragmentElement}, ${JSON.stringify(request)})`)
          } finally {
            if (id === contextId) await run(`__barkReadParse(${number}, ${JSON.stringify(nodes ?? null)})`, contextId)
          }
        }
      } finally {
        await browser.close()
      }
    })
    replaying = next.catch(() => {})
    return next
  }
  const look = async (part) => {
    await ensure()
    await replay()
    const opened = Array.from({ length: others }, () => REFUSED.page)
    others = 0
    return [...opened, ...(await run(`__barkCensus(${JSON.stringify(part.name)}, ${JSON.stringify((part.json.layers ?? []).map((l) => l.box))})`)).map(said)]
  }
  look.placement = async (name) => {
    await ensure()
    await replay()
    return [...(await run(`__barkPlacement(${JSON.stringify(name)})`)), ...(await shadowAbove(name))]
  }
  /** Each element that holds a stage of the part and hosts a shadow root, of any mode and however it was made: asked
      of the browser's own tree, at the look, element by element. A holder the browser gives no answer for fails. */
  const shadowAbove = async (name) => {
    const objectGroup = 'barkui-holders'
    const t0 = Date.now()
    const ask = (method, params) => within(cdp.send(method, params), `${method} gave no answer in ${ASK_MS / 1000} s`)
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
          fails.push(HOLDER_UNREAD(who, e.message))
        }
      }
    } catch (e) {
      fails.push(HOLDERS_UNLISTED(name, e.message))
    } finally {
      await cdp.send('Runtime.releaseObjectGroup', { objectGroup }).catch(() => {})
      holderReads.looks++
      holderReads.ms += Date.now() - t0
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
    looks.n++
    looks.ms += Date.now() - t0
  }
}
/** How many of those looks this process made, and how long they took: the selftest prints what they cost. */
export const looks = { n: 0, ms: 0 }
/** What asking the browser about the holders of stages cost, over a process: looks, holders read, and ms. */
export const holderReads = { looks: 0, holders: 0, ms: 0 }
export const holderSentence = () => `placement: ${holderReads.looks} looks asked the browser about ${holderReads.holders} holders of a stage, in ${(holderReads.ms / 1000).toFixed(1)} s`
// One answer from the browser, or a fail by name after ASK_MS.
const ASK_MS = 5000
const within = (p, why) => {
  let timer
  return Promise.race([p, new Promise((_, no) => (timer = setTimeout(() => no(new Error(why)), ASK_MS)))]).finally(() => clearTimeout(timer))
}

/** The fail for a layer whose box is not open once its "open" input settles. */
export const LATE = (name) => `${name} is not open in the top layer once its "open" input settles: it opened later than the check waits, or not at all; a layer opens at once on its input`

const isOpen = (page, part, box) => page.barkCheck(([n, s, top]) => !!document.querySelector(`[data-part="${n}"] ${s}`)?.matches(top), [part.name, box, ':popover-open, :modal'])

/** Each of the part's layers opened by its own input, read by `read` while open, then closed by its input. The
    fails of each, with what opening or closing did not do; `read(layer)` returns the fails of that reading. */
export async function eachLayer(page, part, read) {
  const fails = []
  for (const layer of part.json.layers ?? []) {
    const name = `the layer ${layer.box}`
    try {
      await limit(drive(page, part, layer.open, `opening ${name}`), STEP_MS, `opening ${name}`)
      for (const f of await unnamedNow(page, part)) fails.push(`after opening ${name}: ${f}`)
      if (!(await isOpen(page, part, layer.box))) {
        fails.push(LATE(name))
        continue
      }
      fails.push(...(await read(layer)))
    } catch (e) {
      fails.push(String(e.message).split('\n')[0])
    } finally {
      try {
        await limit(drive(page, part, layer.close, `closing ${name}`), STEP_MS, `closing ${name}`)
        if (await isOpen(page, part, layer.box)) fails.push(`${name} is still open after its "close" input`)
        for (const f of await unnamedNow(page, part)) fails.push(`after closing ${name}: ${f}`)
      } catch (e) {
        fails.push(String(e.message).split('\n')[0])
      }
    }
  }
  return fails
}
