// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// barkui-tools.css: BarkUI for tools that stand on top of another page, in the same document. The page is somebody
// else's: nothing here may change it, and its own plain rules (button { … }, * { … }) may not change the tools.
// It is made from the same sheets as the rest of the folder, never written twice. For each rule:
//   reach   the last element of its selector must be a [data-barkui] or stand in one; what stood on :root stands there
//   strength  the layers are taken away and each becomes a count of :not(#_), so the order between them is what it was,
//           and a page's rule with no id and no !important loses to every one of them
//   stop    nothing on a [data-barkui="off"] or in one, however deep: a page drawn inside a tool. It weighs nothing, and it is
//           written on every rule, also one inside another that reaches further down
//   state   each of UI SDK's state attributes also reads what the browser and ARIA say, for tools with no script
// Left out: what is only for a page of our own (PAGE), and what is only for a part printed with no script (PRINTED).
import postcss from 'postcss'
import { splitList } from '../check/selectors.mjs'

export const ROOT = '[data-barkui]'
const INSIDE = `:where(${ROOT}, ${ROOT} *)`
const OFF = '[data-barkui="off"]'
export const STOP = `:where(:not(${OFF}, ${OFF} *))`
/** The layers of the folder, weakest first; a rule in no layer is stronger than all of them. css/tools.css stands on
    both sides: its guard, against the page's own rules, under everything, and the rest over it. */
export const RANKS = ['guard', 'ui-sdk', 'bark-base', 'bark-parts', 'bark-corner', 'bark-focus', null, 'tools']
export const lift = (layer) => ':not(#_)'.repeat(RANKS.indexOf(layer) + 1)
export const PAGE = [':where(html)', ':where(body)', ':where(::selection)', ':where(body[data-look="clean"])', ':where(html[data-look="clean"]) :where(body:not([data-look]))']
export const PRINTED = ['[data-slot="popover-content"]:not([data-open])', '[data-slot="dialog-content"]:not([data-open]):not([popover])']
/** The tokens sheet paints any element that names a skin, a surface or a depth, over every layer. On a root that is
    itself a part (a solid button on a surface) that would paint over the part, so here it stands under them all. */
export const PAINT = /^:where\(\[data-(skin|surface|depth)/
/** What fills a part. Where one of these says transparent, a part that names a surface shows that surface's ground
    (--bark-own-ground, css/tools.css), or the surface's ink would stand on the page's. */
const GROUND = /^(background(-color)?|--bark-[\w-]+-bg)$/
/** What each state attribute reads beside itself. */
export const STATES = {
  '[data-disabled]': [':disabled', '[aria-disabled="true"]'],
  '[data-pressed]': ['[aria-pressed="true"]'],
  '[data-checked]': ['[aria-checked="true"]'],
  '[data-indeterminate]': ['[aria-checked="mixed"]:where([data-slot="checkbox"])'],
  '[data-unchecked]': ['[aria-checked="false"]'],
  '[data-selected]': ['[aria-selected="true"]'],
  '[data-open]': ['[aria-expanded="true"]'],
  '[data-invalid]': ['[aria-invalid="true"]'],
  '[data-highlighted]': [':hover', ':focus-visible'],
}
export const states = (selector) => selector.replace(/\[data-[a-z]+\]/g, (hook) => (STATES[hook] ? `:is(${[hook, ...STATES[hook]].join(', ')})` : hook))

/** A selector and the pseudo-element at its end, which must stay last. */
const parted = (selector) => /^([^]*?)((?:::[\w-]+(?:\([^)]*\))?)?)$/.exec(selector).slice(1)
/** A selector with everything in brackets taken out, so that only its own combinators are left. */
function bare(selector) {
  let text = selector.replace(/"[^"]*"/g, '')
  while (/[([][^()[\]]*[)\]]/.test(text)) text = text.replace(/[([][^()[\]]*[)\]]/g, '')
  return text
}
/** One selector of a rule inside another. Where it speaks of the same element (&:hover) the outer rule has the stop. */
function within(selector) {
  if (/^&/.test(selector) && !/[\s>+~]/.test(bare(selector))) return states(selector)
  const [subject, pseudo] = parted(selector)
  return `${states(subject)}${STOP}${pseudo}`
}

/** One selector of a rule outside every other rule, lifted and held inside the tools. */
function reach(selector, layer) {
  const onRoot = selector.replace(':where(:root, :host)', `:where(${ROOT})`).replace(/:root\b/g, ROOT)
  const [subject, pseudo] = parted(onRoot)
  // A root is a root by name: it needs no second word that it stands in one.
  return `${states(subject)}${onRoot === selector ? INSIDE : ''}${lift(layer)}${STOP}${pseudo}`
}

/** `sheets` as [css, layer or null], in the order the folder loads them. */
export function toolsSheet(sheets) {
  const out = postcss.root()
  const walk = (nodes, into, layer, scoped) => {
    for (const node of nodes) {
      if (node.type === 'comment') continue
      if (node.type === 'rule') {
        const rule = node.clone()
        const arms = splitList(node.selector.replace(/\s+/g, ' ')).filter((s) => !PAGE.includes(s) && !PRINTED.includes(s))
        if (!arms.length) continue
        // In an @scope the scope's own root is held inside the tools and its limit is the stop (below), and with them all
        // it reaches.
        rule.selectors = arms.map((s) => (scoped ? `${states(s)}${lift(layer)}` : reach(s, PAINT.test(s) ? 'guard' : layer)))
        rule.walkRules((inner) => { inner.selectors = splitList(inner.selector.replace(/\s+/g, ' ')).map(scoped ? states : within) })
        rule.walkComments((c) => { c.remove() })
        // On a root, inherit is the page's own face (css/tools.css, --bark-root-font).
        rule.walkDecls('font', (d) => { if (d.value === 'inherit') d.value = 'var(--bark-root-font, inherit)' })
        // A ::before is drawn on the part, never under it: it stays as it is.
        const pseudo = (n) => n.type === 'rule' && (n.selector.includes('::') || (n.parent && pseudo(n.parent)))
        rule.walkDecls(GROUND, (d) => {
          let holder = d.parent
          while (holder.type !== 'rule') holder = holder.parent
          if (d.value === 'transparent' && !pseudo(holder)) d.value = 'var(--bark-own-ground, transparent)'
        })
        into.append(rule)
      } else if (node.name === 'layer') {
        if (node.nodes) walk(node.nodes, into, node.params, scoped)
      } else if (node.name === 'keyframes') into.append(node.clone())
      else if (node.name === 'media' || node.name === 'scope') {
        const holder = postcss.atRule({ name: node.name, params: node.params })
        if (node.name === 'scope') {
          const m = /^\((.*)\) to \((.*)\)$/.exec(node.params.replace(/\s+/g, ' '))
          if (!m) throw new Error(`tools-sheet: cannot read @scope ${node.params}`)
          holder.params = `(${splitList(m[1]).map((s) => `${s}${INSIDE}${STOP}`).join(', ')}) to (${m[2]}, ${OFF})`
        }
        walk(node.nodes, holder, layer, scoped || node.name === 'scope')
        if (holder.nodes?.length) into.append(holder)
      } else throw new Error(`tools-sheet: @${node.name} has no way into barkui-tools.css yet`)
    }
  }
  for (const [css, layer] of sheets) walk(postcss.parse(css).nodes, out, layer, false)
  return `${out.toString().trim()}\n`
}
