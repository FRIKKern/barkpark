// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// Whether a selector matches an element, for dist-cascade.mjs. jsdom's own matcher misreads a selector list inside
// :is(), :where() and :not() that holds spaces or more of the same, and says so by a wrong answer, not an error. This
// reads the grammar these sheets use: compounds and the four combinators, attributes, :is :where :not :has, the
// structural pseudo-classes, :disabled. What only a person sets (:hover, :focus-visible) matches nothing; a test
// holds it with data-pin. A name it does not know is an error, never a no.
import { splitTop } from './dist-cascade.mjs'

const cache = new Map()
/** A selector as [{ compound, combinator before it }], each compound a list of tests on one element. */
function parse(selector) {
  if (cache.has(selector)) return cache.get(selector)
  const steps = []
  let tests = []
  let slots = null
  let before = null
  let i = 0
  const close = (open, shut) => {
    let depth = 1
    let quote = null
    const from = ++i
    for (; depth && i < selector.length; i++) {
      const c = selector[i]
      if (quote) quote = c === quote ? null : quote
      else if (c === '"' || c === "'") quote = c
      else if (c === open) depth++
      else if (c === shut) depth--
    }
    return selector.slice(from, i - 1)
  }
  const name = () => {
    const [m] = /^-?[\w-]+/.exec(selector.slice(i)) ?? ['']
    i += m.length
    return m
  }
  const step = (next) => {
    if (tests.length) steps.push({ tests, slots, before })
    tests = []
    slots = null
    before = next
  }
  while (i < selector.length) {
    const c = selector[i]
    if (/[\s>+~]/.test(c)) {
      const [m] = /^[\s>+~]+/.exec(selector.slice(i))
      i += m.length
      if (i < selector.length || m.trim()) step(m.trim() || ' ')
    } else if (c === '*') i++, tests.push(() => true)
    else if (c === '[') {
      const text = close('[', ']')
      const [, slot] = /^data-slot="([\w-]+)"$/.exec(text) ?? []
      if (slot) slots ??= new Set([slot])
      tests.push(attribute(text))
    }
    else if (c === '#') i++, tests.push(((id) => (el) => el.id === id)(name()))
    else if (c === '.') i++, tests.push(((cl) => (el) => el.classList.contains(cl))(name()))
    else if (c === ':' && selector[i + 1] === ':') {
      i += 2
      name()
      if (selector[i] === '(') close('(', ')')
      tests.push(() => false)
    } else if (c === ':') {
      i++
      const pseudo = name().toLowerCase()
      const arg = selector[i] === '(' ? close('(', ')') : null
      if (!slots && (pseudo === 'is' || pseudo === 'where')) slots = slotsOf(splitTop(arg))
      tests.push(pseudoTest(pseudo, arg, selector))
    } else {
      const tag = name().toLowerCase()
      if (!tag) throw new Error(`select: cannot read ${selector} at ${i}`)
      tests.push((el) => el.localName === tag)
    }
  }
  if (tests.length) steps.push({ tests, slots, before })
  cache.set(selector, steps)
  return steps
}

function attribute(text) {
  const m = /^\s*([\w-]+)\s*(?:([~|^$*]?)=\s*(?:"([^"]*)"|'([^']*)'|([\w-]+))\s*)?$/.exec(text)
  if (!m) throw new Error(`select: cannot read [${text}]`)
  const [, key, op] = m
  const want = m[3] ?? m[4] ?? m[5]
  if (want === undefined) return (el) => el.hasAttribute(key)
  return (el) => {
    const got = el.getAttribute(key)
    if (got === null) return false
    if (op === '~') return got.split(/\s+/).includes(want)
    if (op === '|') return got === want || got.startsWith(`${want}-`)
    if (op === '^') return want !== '' && got.startsWith(want)
    if (op === '$') return want !== '' && got.endsWith(want)
    if (op === '*') return want !== '' && got.includes(want)
    return got === want
  }
}

/** An element and the ones after it, by their sibling links: jsdom's `children` looks names up each time it is copied, and
    that was much of the matching's time. */
const onward = (first) => {
  const all = []
  for (let k = first; k; k = k.nextElementSibling) all.push(k)
  return all
}
const kin = (el) => (el.parentElement ? onward(el.parentElement.firstElementChild) : [el])
const alike = (el) => kin(el).filter((k) => k.localName === el.localName)
const nth = (arg) => {
  const [, a, b] = { odd: [0, 2, 1], even: [0, 2, 0] }[arg.trim()] ?? /^(?:([+-]?\d*)n)?\s*([+-]?\s*\d+)?$/.exec(arg.trim())
  const step = a === undefined ? 0 : a === '' || a === '+' ? 1 : a === '-' ? -1 : Number(a)
  const from = Number(String(b ?? 0).replace(/\s/g, ''))
  return (n) => (step === 0 ? n === from : (n - from) / step >= 0 && (n - from) % step === 0)
}
const NEVER = new Set(['hover', 'active', 'focus', 'focus-visible', 'focus-within', 'host', 'indeterminate', 'autofill', '-webkit-autofill', 'popover-open', 'modal', 'user-invalid', 'placeholder-shown', 'fullscreen'])
function pseudoTest(pseudo, arg, whole) {
  if (NEVER.has(pseudo)) return () => false
  // A scope's root is known only to who reads the scope (dist-cascade.mjs), so it is read there, never here.
  if (pseudo === 'scope') return () => { throw new Error(`select: :scope in ${whole} is read by its scope`) }
  if (pseudo === 'is' || pseudo === 'where') return any(arg)
  if (pseudo === 'not') return ((hit) => (el) => !hit(el))(any(arg))
  if (pseudo === 'has') return ((arms) => (el) => arms.some((arm) => has(el, arm)))(splitTop(arg))
  const place = {
    root: (el) => el === el.ownerDocument.documentElement,
    empty: (el) => !el.childNodes.length,
    disabled: (el) => /^(button|input|select|textarea|option|fieldset)$/.test(el.localName) && el.hasAttribute('disabled'),
    enabled: (el) => /^(button|input|select|textarea|option|fieldset)$/.test(el.localName) && !el.hasAttribute('disabled'),
    checked: (el) => el.hasAttribute('checked'),
    defined: (el) => !el.localName.includes('-'),
    'first-child': (el) => kin(el)[0] === el,
    'last-child': (el) => kin(el).at(-1) === el,
    'only-child': (el) => kin(el).length === 1,
    'first-of-type': (el) => alike(el)[0] === el,
    'last-of-type': (el) => alike(el).at(-1) === el,
    'only-of-type': (el) => alike(el).length === 1,
  }[pseudo]
  if (place) return place
  if (/^nth-/.test(pseudo) && arg && !/\bof\b/.test(arg)) {
    const hit = nth(arg)
    const row = pseudo.endsWith('of-type') ? alike : kin
    return (el) => hit((pseudo.includes('last') ? row(el).reverse() : row(el)).indexOf(el) + 1)
  }
  throw new Error(`select: :${pseudo} in ${whole}`)
}
const any = (list) => ((arms) => (el) => arms.some((arm) => selects(el, arm)))(splitTop(list))

function has(el, arm) {
  const [, lead = ' ', rest] = /^\s*([>+~])?\s*([^]*)$/.exec(arm)
  const pool = lead === '>' ? onward(el.firstElementChild) : lead === ' ' ? [...el.querySelectorAll('*')] : kin(el).slice(kin(el).indexOf(el) + 1, lead === '+' ? kin(el).indexOf(el) + 2 : undefined)
  return pool.some((k) => selects(k, rest))
}

function at(el, steps, i) {
  const { tests, before } = steps[i]
  for (const test of tests) if (!test(el)) return false
  if (i === 0) return true
  if (before === '>') return Boolean(el.parentElement) && at(el.parentElement, steps, i - 1)
  if (before === '+') return Boolean(el.previousElementSibling) && at(el.previousElementSibling, steps, i - 1)
  for (let k = before === '~' ? el.previousElementSibling : el.parentElement; k; k = before === '~' ? k.previousElementSibling : k.parentElement) if (at(k, steps, i - 1)) return true
  return false
}

/** The data-slot values an element must have one of for any of these selectors to match it, or null when it may have
    any: what lets a reader of a whole sheet pass over the rules of other parts. */
export function slotsOf(arms) {
  const all = arms.map((arm) => parse(arm).at(-1)?.slots ?? null)
  return all.length && all.every(Boolean) ? new Set(all.flatMap((s) => [...s])) : null
}

/** Whether one selector, with no list outside its brackets, matches `el`. */
export function selects(el, selector) {
  const steps = parse(selector)
  return at(el, steps, steps.length - 1)
}
