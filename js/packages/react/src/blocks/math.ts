// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// equation (B025) — server-side TeX -> MathML, zero client JS. Native <math>
// renders in every modern browser. A bounded, deterministic tokenizer/parser
// (NOT a full TeX engine): \frac{a}{b}, ^/_ super/subscripts, and a fixed
// greek-letter/operator macro table. Anything outside that table degrades
// honestly to an <mtext> of the raw macro — never a fabricated render. This
// is the JS twin of pdrender's texToUnicode (equation.go) and
// data_viz.ex's tex_to_mathml/1, same macro table and grammar.

import { type Block, escapeHtml, str } from '../inline'
import type { RenderCtx } from './chrome'

type Emit = (block: Block, ctx: RenderCtx) => string

const MACROS: Record<string, string> = {
  '\\alpha': 'α',
  '\\beta': 'β',
  '\\gamma': 'γ',
  '\\delta': 'δ',
  '\\epsilon': 'ε',
  '\\theta': 'θ',
  '\\lambda': 'λ',
  '\\mu': 'μ',
  '\\pi': 'π',
  '\\sigma': 'σ',
  '\\phi': 'φ',
  '\\omega': 'ω',
  '\\Delta': 'Δ',
  '\\Gamma': 'Γ',
  '\\Sigma': 'Σ',
  '\\Omega': 'Ω',
  '\\infty': '∞',
  '\\sum': '∑',
  '\\int': '∫',
  '\\prod': '∏',
  '\\partial': '∂',
  '\\nabla': '∇',
  '\\cdot': '·',
  '\\times': '×',
  '\\div': '÷',
  '\\pm': '±',
  '\\mp': '∓',
  '\\leq': '≤',
  '\\geq': '≥',
  '\\neq': '≠',
  '\\approx': '≈',
  '\\equiv': '≡',
  '\\to': '→',
  '\\rightarrow': '→',
  '\\leftarrow': '←',
  '\\in': '∈',
  '\\notin': '∉',
  '\\subset': '⊂',
  '\\cup': '∪',
  '\\cap': '∩',
  '\\forall': '∀',
  '\\exists': '∃',
  '\\sqrt': '√',
}

const OPERATORS = /[+\-*=\/()<>,]/

// A token is a whole named macro or one non-whitespace character. Keep
// whitespace out of the token stream so it does not break a digit run.
interface Cursor {
  tokens: string[]
  pos: number
}

function peek(c: Cursor): string | undefined {
  return c.tokens[c.pos]
}

// Read a brace group or, when the braces are omitted, a single atom.
function parseAtom(c: Cursor): string {
  const token = peek(c)
  if (token === undefined) return ''
  c.pos++

  if (token === '{') {
    const inner = parseRow(c)
    if (peek(c) === '}') c.pos++
    return `<mrow>${inner}</mrow>`
  }
  if (token === '\\frac') {
    const num = parseAtom(c)
    const den = parseAtom(c)
    return `<mfrac><mrow>${num}</mrow><mrow>${den}</mrow></mfrac>`
  }
  if (token.length > 1) {
    const symbol = MACROS[token]
    return symbol === undefined
      ? `<mtext>${escapeHtml(token)}</mtext>`
      : `<mi>${escapeHtml(symbol)}</mi>`
  }
  if (/^[0-9]$/.test(token)) {
    let digits = token
    while (/^[0-9.]$/.test(peek(c) ?? '')) digits += c.tokens[c.pos++]
    return `<mn>${digits}</mn>`
  }
  // Stray script markers and closing braces have no atom to render.
  if (token === '^' || token === '_' || token === '}') return ''
  const tag = OPERATORS.test(token) ? 'mo' : 'mi'
  return `<${tag}>${escapeHtml(token)}</${tag}>`
}

// parseRow reads atoms until a closing brace or end of input, attaching any
// immediately-following ^/_ as an msup/msub/msubsup wrapper around the base.
function parseRow(c: Cursor): string {
  let out = ''
  while (c.pos < c.tokens.length && peek(c) !== '}') {
    let base = parseAtom(c)
    let sup = ''
    let sub = ''
    while (peek(c) === '^' || peek(c) === '_') {
      if (c.tokens[c.pos++] === '^') sup = parseAtom(c)
      else sub = parseAtom(c)
    }
    if (sup && sub)
      base = `<msubsup><mrow>${base}</mrow><mrow>${sub}</mrow><mrow>${sup}</mrow></msubsup>`
    else if (sup) base = `<msup><mrow>${base}</mrow><mrow>${sup}</mrow></msup>`
    else if (sub) base = `<msub><mrow>${base}</mrow><mrow>${sub}</mrow></msub>`
    out += base
  }
  return out
}

/** Convert one TeX math source string to a MathML row (no outer <math>). */
export function texToMathMlRow(tex: string): string {
  return parseRow({ tokens: tex.match(/\\[a-zA-Z]+|\S/g) ?? [], pos: 0 })
}

const equation: Emit = (block, ctx) => {
  const tex = str(block.tex).trim()
  if (tex === '')
    return `<div class="bp-equation bp-equation--empty">${ctx.t('equation — no tex source')}</div>`
  const row = texToMathMlRow(tex)
  const displayAttr = block.display === true ? ' display="block"' : ''
  return `<div class="bp-equation"><math${displayAttr}>${row}</math></div>`
}

export const mathEmitters: Record<string, Emit> = {
  equation,
}
