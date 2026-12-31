// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// A small cascade for the dist test. jsdom builds the page, but its own CSS parser drops a sheet with @layer and nested
// rules, so postcss reads the sheet here, select.mjs matches, and this file resolves what a browser would:
// layers, specificity, source order, nesting, @scope, inheritance of custom properties, var() and light-dark(). Media
// queries are read for a light, wide screen with no forced colours, unless a test names another. Enough to ask "what
// does this element get", not a browser.
import postcss from 'postcss'
import { selects, slotsOf } from './select.mjs'

const SCREEN = { 'prefers-color-scheme': 'light', 'forced-colors': 'none', 'prefers-reduced-motion': 'no-preference', 'prefers-contrast': 'no-preference', hover: 'hover', pointer: 'fine' }
const WIDTH = 1280
const INHERITED = new Set(['color', 'font-family', 'color-scheme'])

/** Splits on `sep` at the top level only, outside brackets and strings. */
export function splitTop(text, sep = ',') {
  const out = []
  let depth = 0
  let quote = null
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (quote) quote = c === quote && text[i - 1] !== '\\' ? null : quote
    else if (c === '"' || c === "'") quote = c
    else if (c === '(' || c === '[') depth++
    else if (c === ')' || c === ']') depth--
    else if (c === sep && depth === 0) {
      out.push(text.slice(start, i).trim())
      start = i + 1
    }
  }
  out.push(text.slice(start).trim())
  return out.filter(Boolean)
}

function mediaMatches(params, screen) {
  return splitTop(params).some((query) => {
    const negate = /^not\s/i.test(query)
    const tests = [...query.matchAll(/\(([^()]+)\)/g)].map(([, feature]) => {
      const [name, value = ''] = feature.split(':').map((s) => s.trim().toLowerCase())
      if (name === 'min-width' || name === 'max-width') {
        const px = parseFloat(value) * (/r?em$/.test(value) ? 16 : 1)
        const width = screen.width ?? WIDTH
        return name === 'min-width' ? width >= px : width <= px
      }
      return screen[name] !== undefined && screen[name] === value
    })
    const all = tests.length > 0 && tests.every(Boolean)
    return negate ? !all : all
  })
}

/** Specificity as [ids, classes, types] for one complex selector. */
export function specificity(selector) {
  const score = [0, 0, 0]
  const add = (s) => s.forEach((n, i) => (score[i] += n))
  let rest = selector.replace(/\\./g, '_')
  for (;;) {
    const m = rest.match(/:(where|is|not|has)\(/i)
    if (!m) break
    const open = m.index + m[0].length
    let depth = 1
    let i = open
    while (depth && i < rest.length) depth += rest[i] === '(' ? 1 : rest[i] === ')' ? -1 : 0, i++
    if (m[1].toLowerCase() !== 'where') {
      const best = splitTop(rest.slice(open, i - 1)).map(specificity).sort((a, b) => b[0] - a[0] || b[1] - a[1] || b[2] - a[2])[0]
      if (best) add(best)
    }
    rest = `${rest.slice(0, m.index)} ${rest.slice(i)}`
  }
  rest = rest.replace(/\[[^\]]*\]/g, () => (score[1]++, ' '))
  score[0] += (rest.match(/#[\w-]+/g) ?? []).length
  score[1] += (rest.match(/\.[\w-]+|:(?!:)[\w-]+(\([^)]*\))?/g) ?? []).length
  score[2] += (rest.match(/(^|[\s>+~(])[a-z][\w-]*|::[\w-]+/gi) ?? []).length
  return score
}

const nest = (parent, child) =>
  splitTop(child).map((c) => (c.includes('&') ? c.replaceAll('&', `:is(${parent})`) : `:is(${parent}) ${c}`)).join(', ')

/** How a selector in an @scope says "the scope's root, and what stands under it". Without it, or :scope alone, a browser
    leaves the root itself out, and this file would too easily say otherwise; so nothing else is read there. */
const REACH = ':where(:scope, :scope *)'

/** `(from) to (until)` of an @scope as two selector lists; `until` may be empty. */
function scopeOf(params) {
  const parts = []
  for (let i = 0; i < params.length; i++) {
    if (params[i] !== '(') continue
    const open = i + 1
    for (let depth = 1; depth; ) depth += params[++i] === '(' ? 1 : params[i] === ')' ? -1 : 0
    parts.push(params.slice(open, i))
  }
  return { from: splitTop(parts[0].replace(/\s+/g, ' ')), until: splitTop((parts[1] ?? '').replace(/\s+/g, ' ')) }
}

/** Whether `el` lies in a scope: some root at or above it, with no limit from below the root down to `el` itself. */
function inScope(el, { from, until }, test) {
  for (let root = el; root; root = root.parentElement) {
    if (from.some((s) => selects(root, s)) && test(root)) return true
    if (until.some((s) => selects(root, s))) return false
  }
  return false
}

/** The sheet as flat rules, with its layer order and @font-face blocks. `screen` overrides the media features. */
export function readSheet(css, screen = {}) {
  const features = { ...SCREEN, ...screen }
  const layers = []
  const rules = []
  const faces = []
  const visit = (node, ctx) => {
    // Keep each run of declarations in place, including those after a nested rule or @media.
    let decls = []
    const flush = () => {
      if (decls.length && ctx.selector && ctx.media)
        rules.push({ selector: ctx.selector, layer: ctx.layer, scope: ctx.scope, order: rules.length, decls })
      decls = []
    }
    for (const child of node.nodes ?? []) {
      if (child.type === 'decl') {
        decls.push({ prop: child.prop, value: child.value, important: child.important })
        continue
      }
      if (child.type === 'comment') continue
      flush()
      if (child.type === 'rule') {
        const selector = ctx.selector ? nest(ctx.selector, child.selector) : child.selector
        visit(child, { ...ctx, selector })
      } else if (child.type === 'atrule') {
        const name = child.name.toLowerCase()
        let inner = null
        if (name === 'layer') {
          let names = splitTop(child.params).map((n) => (ctx.layer ? `${ctx.layer}.${n}` : n))
          if (child.nodes && !names.length) names = [`anonymous-${layers.length}`]
          for (const n of names) if (!layers.includes(n)) layers.push(n)
          if (child.nodes) inner = { ...ctx, layer: names[0] }
        } else if (name === 'media') inner = { ...ctx, media: ctx.media && mediaMatches(child.params, features) }
        else if (name === 'supports') inner = ctx
        else if (name === 'scope') inner = { ...ctx, scope: scopeOf(child.params) }
        else if (name === 'font-face') faces.push(Object.fromEntries((child.nodes ?? []).filter((n) => n.type === 'decl').map((d) => [d.prop, d.value])))
        if (inner) visit(child, inner)
      }
    }
    flush()
  }
  visit(postcss.parse(css), { layer: null, media: true, selector: null, scope: null })
  return { layers, rules, faces }
}

/** A resolver over a jsdom document: `value(element, property)` is the resolved value of the property there. */
export function cascade(sheet) {
  const rank = (layer) => (layer === null ? sheet.layers.length : sheet.layers.indexOf(layer))
  const matchers = sheet.rules.map((rule) => ({
    rule,
    parts: splitTop(rule.selector)
      .filter((s) => !s.includes('::'))
      .map((s) => {
        const lone = /^:scope(:not\(#_\))*$/.test(s)
        if (rule.scope && !lone && !s.includes(REACH)) throw new Error(`cascade: ${s} in an @scope leaves out the scope's own root; write ${REACH}`)
        return { s: lone ? s : s.replaceAll(REACH, ''), spec: specificity(s) }
      }),
  })).map((m) => ({ ...m, slots: slotsOf(m.parts.map(({ s }) => s)) }))
  const declared = new WeakMap()
  const computed = new WeakMap()

  /** The rules that match `el`, each with its best matching specificity. */
  function matching(el) {
    const found = []
    const slot = el.getAttribute('data-slot')
    for (const { rule, parts, slots } of matchers) {
      if (slots && !slots.has(slot)) continue
      const hits = parts.filter(({ s }) =>
        // A scope's root is lifted by barkui-tools.css (:scope:not(#_)…), and stands alone in a selector.
        /^:scope(:not\(#_\))*$/.test(s)
          ? Boolean(rule.scope) && inScope(el, rule.scope, (root) => root === el)
          : selects(el, s) && (!rule.scope || inScope(el, rule.scope, () => true)),
      )
      if (hits.length) found.push({ rule, spec: hits.map((h) => h.spec).sort((a, b) => b[0] - a[0] || b[1] - a[1] || b[2] - a[2])[0] })
    }
    return found
  }

  /** Every declaration that reaches `el`, the weakest first. */
  function ordered(el) {
    const all = matching(el).flatMap(({ rule, spec }) => rule.decls.map((d) => ({ ...d, spec, layer: rank(rule.layer), order: rule.order })))
    const key = (d) => [d.important ? 1 : 0, d.important ? -d.layer : d.layer, ...d.spec, d.order]
    all.sort((a, b) => {
      const ka = key(a)
      const kb = key(b)
      for (let i = 0; i < ka.length; i++) if (ka[i] !== kb[i]) return ka[i] - kb[i]
      return 0
    })
    return all
  }

  function declarations(el) {
    if (declared.has(el)) return declared.get(el)
    const won = new Map(ordered(el).map((d) => [d.prop, d.value]))
    declared.set(el, won)
    return won
  }

  /** The element's custom properties, var() resolved where they are declared, as a browser computes them. */
  function customs(el) {
    if (!el) return new Map()
    if (computed.has(el)) return computed.get(el)
    const own = declarations(el)
    const result = new Map(customs(el.parentElement))
    const busy = new Set()
    const get = (name) => {
      if (!own.has(name)) return result.get(name)
      if (busy.has(name)) return undefined
      busy.add(name)
      const value = substitute(own.get(name), get)
      busy.delete(name)
      // `initial` on a custom property is no value at all: var() takes its fallback, in another name too.
      return value === 'initial' ? undefined : value
    }
    for (const name of own.keys()) if (name.startsWith('--')) result.set(name, get(name))
    computed.set(el, result)
    return result
  }

  function value(el, property) {
    if (property.startsWith('--')) return customs(el).get(property)
    const own = declarations(el).get(property)
    if (own === undefined) return INHERITED.has(property) && el.parentElement ? value(el.parentElement, property) : undefined
    return substitute(own, (name) => customs(el).get(name))
  }

  const isDark = (el) => /\bdark\b/.test(value(el, 'color-scheme') ?? '') && !/\blight\b/.test(value(el, 'color-scheme') ?? '')
  /** A colour with light-dark() picked for the element's colour scheme. */
  const colour = (el, property) => lightDark(value(el, property), isDark(el))
  /** What fills `el`: the last word of background and background-color, since a sheet says it either way. */
  const fill = (el) => lightDark(substitute(ordered(el).findLast((d) => d.prop === 'background' || d.prop === 'background-color')?.value, (name) => customs(el).get(name)), isDark(el))
  /** The properties the sheet sets on `el`, from the same reading `value` answers from. */
  const properties = (el) => [...declarations(el).keys()]
  return { value, colour, fill, matching, properties }
}

function substitute(text, get) {
  if (text === undefined) return undefined
  let out = text
  for (let guard = 0; guard < 64 && out.includes('var('); guard++) {
    const start = out.lastIndexOf('var(')
    let depth = 1
    let i = start + 4
    while (depth && i < out.length) depth += out[i] === '(' ? 1 : out[i] === ')' ? -1 : 0, i++
    const [name, ...fallback] = splitTop(out.slice(start + 4, i - 1))
    const got = get(name.trim()) ?? (fallback.length ? fallback.join(', ') : undefined)
    if (got === undefined) return undefined
    out = out.slice(0, start) + got + out.slice(i)
  }
  return out.trim()
}

/** Picks the light or dark arm of every light-dark() in `text`. */
export function lightDark(text, dark) {
  if (text === undefined) return undefined
  let out = text
  for (let at = out.indexOf('light-dark('); at !== -1; at = out.indexOf('light-dark(')) {
    let depth = 1
    let i = at + 11
    while (depth && i < out.length) depth += out[i] === '(' ? 1 : out[i] === ')' ? -1 : 0, i++
    const [light, darkArm] = splitTop(out.slice(at + 11, i - 1))
    out = out.slice(0, at) + (dark ? darkArm : light) + out.slice(i)
  }
  return out
}
