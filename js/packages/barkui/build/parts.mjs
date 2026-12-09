// Part discovery. A part is a folder under parts/ holding its own files and
// nothing else needs to know about it: the showroom, the check and the tests
// read the directory. Adding a part never edits a file outside its folder.
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { defaultTreeAdapter, html, parseFragment } from 'parse5'
import { lintDemo } from './demo-lint.mjs'
import { readCustomElements } from '../sdk/assets.mjs'
import { hasBehavior } from '../sdk/registrations.mjs'

export const REQUIRED_FILES = ['part.json', 'part.css', 'example.html', 'press.mjs']
// Optional: demo.mjs, bundled into the showroom when present: `export default function (root)`,
// called with this part's own [data-part] element (wires a demo, never a look).
export const OPTIONAL_FILES = ['demo.mjs']
const JSON_FIELDS = { name: 'string', family: 'string', element: 'string', summary: 'string', imports: 'array' }

export const partsDir = join(import.meta.dirname, '..', 'parts')

export function discoverParts(dir = partsDir) {
  const names = readdirSync(dir, { withFileTypes: true })
    .filter((e) => e.isDirectory() && !e.name.startsWith('.'))
    .map((e) => e.name)
    .sort()
  const parts = names.map((name) => readPart(join(dir, name), name))
  // Ids are unique across the whole showroom page: every part prints only ids
  // under its own name, and no two parts print the same one.
  const owner = new Map()
  for (const p of parts) {
    for (const [, id] of p.example.matchAll(/\sid\s*=\s*["']?([^"'\s>]+)/gi)) {
      if (!id.startsWith(`${p.name}-`)) throw new Error(`parts/${p.name}: example.html id "${id}" must start with "${p.name}-"`)
      if (owner.has(id)) throw new Error(`id "${id}" is printed by both parts/${owner.get(id)} and parts/${p.name}`)
      owner.set(id, p.name)
    }
  }
  return parts
}

function readPart(dir, name) {
  const where = `parts/${name}`
  const missing = REQUIRED_FILES.filter((f) => !existsSync(join(dir, f)))
  if (missing.length) throw new Error(`${where}: missing ${missing.join(', ')} (a part folder needs ${REQUIRED_FILES.join(', ')})`)
  let json
  try {
    json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
  } catch (e) {
    throw new Error(`${where}: part.json is not JSON (${e.message})`)
  }
  for (const [key, type] of Object.entries(JSON_FIELDS)) {
    const ok = type === 'array' ? Array.isArray(json[key]) : typeof json[key] === type && json[key].trim() !== ''
    if (!ok) throw new Error(`${where}: part.json needs "${key}" (${type})`)
  }
  for (const name of json.imports) {
    if (!hasBehavior(name)) throw new Error(`${where}: part.json imports unknown BarkUI behavior ${JSON.stringify(name)}; use a name from sdk/`)
  }
  if (json.react !== undefined && typeof json.react !== 'boolean')
    throw new Error(`${where}: part.json "react" must be a boolean`)
  if (json.textOnly !== undefined && !(Array.isArray(json.textOnly) && json.textOnly.every((x) => typeof x === 'string' && x)))
    throw new Error(`${where}: part.json "textOnly" must be a list of selectors (controls that draw no boundary)`)
  const steps = (x) => x && typeof x === 'object' && Object.keys(x).every((k) => ['focus', 'click', 'hover', 'leave', 'keys'].includes(k)) && (x.focus || x.click || x.hover || x.leave === true || x.keys?.length) && ['focus', 'click', 'hover'].every((k) => x[k] === undefined || (typeof x[k] === 'string' && x[k])) && (x.leave === undefined || x.leave === true) && (x.keys === undefined || (Array.isArray(x.keys) && x.keys.every((k) => typeof k === 'string' && k)))
  if (json.layers !== undefined && !(Array.isArray(json.layers) && json.layers.every((l) => l && typeof l.box === 'string' && l.box && steps(l.open) && steps(l.close) && Object.keys(l).every((k) => ['box', 'open', 'close'].includes(k)))))
    throw new Error(`${where}: part.json "layers" must be a list of { box, open, close }: the selector of a box the part opens in the top layer, and the real input (focus, click, hover, leave, keys) that opens and closes it`)
  const covered = notCoveredWrong(json, readFileSync(join(dir, 'part.css'), 'utf8'))
  if (covered) throw new Error(`${where}: ${covered}`)
  if ('allow' in json)
    throw new Error(`${where}: part.json "allow" is gone: a part cannot excuse itself; a property beyond the vocabulary is a row in build/vocabulary.mjs EXTRA, with the values it may take`)
  if (json.name !== name) throw new Error(`${where}: part.json names the part ${JSON.stringify(json.name)}; it must be the folder name`)
  // A demo is handed its own part's root and works inside it only.
  const demo = existsSync(join(dir, 'demo.mjs')) ? join(dir, 'demo.mjs') : null
  if (demo && !/export\s+default\s+(async\s+)?function\s*\w*\s*\(\s*root\b/.test(readFileSync(demo, 'utf8')))
    throw new Error(`${where}: demo.mjs must \`export default function (root)\` and work inside that root`)
  if (demo) {
    const styled = lintDemo(readFileSync(demo, 'utf8'), readFileSync(join(dir, 'part.css'), 'utf8'))
    if (styled) throw new Error(`${where}/demo.mjs line ${styled.line}: ${styled.why}`)
  }
  const exampleText = readFileSync(join(dir, 'example.html'), 'utf8')
  const refused = lintExample(exampleText)
  if (refused) throw new Error(`${where}/example.html line ${refused.line}: ${refused.why}`)
  const files = [...REQUIRED_FILES, ...OPTIONAL_FILES].filter((f) => existsSync(join(dir, f)))
  return {
    name,
    dir,
    json,
    css: readFileSync(join(dir, 'part.css'), 'utf8'),
    example: readFileSync(join(dir, 'example.html'), 'utf8').trim(),
    press: join(dir, 'press.mjs'),
    demo,
    hash: hashFiles(files.map((f) => [f, readFileSync(join(dir, f))])),
  }
}

// What of its library element a part does not style or prove is a row of part.json "notCovered":
// { name, why } for a thing the element or its imports have in UI SDK (a custom element, attribute,
// attribute="value", public property, event or data-* hook, or a comma-separated list of them), or
// { name, why, case: true } for a case rather than a thing (such as "a value longer than its box").
// The showroom prints the list in one place under the part (build/page.mjs), marking case rows as
// cases, so a reader sees it. A case row cannot be checked by machine against the element.
// A sentence of the summary or of part.css's notes that says something is not covered names a row
// of the list, so the list is the one place a reader looks.
// The words that row reads, exactly these and no others, in any case and across line breaks: the ways the parts
// have said "not covered" so far. Its two limits, written in docs/PARTS.md: a sentence that says it in other words
// is not caught; and a row excuses a sentence where its name stands in it as whole words (any case, across line
// breaks, not inside a longer word or name), which says the name is there, not that the sentence is about it.
export const NOT_COVERED_WORDS = ['not styled', 'not covered', 'not proved', 'not judged', 'not on the stage', 'does not style', 'does not cover', 'does not prove', 'do not style', 'do not cover', 'do not prove', 'unstyled', 'unjudged', 'unproved']
const NOT_COVERED = new RegExp(`\\b(${NOT_COVERED_WORDS.map((w) => w.split(' ').join('\\s+')).join('|')})\\b`, 'i')
// A word here is letters, digits, "_" and "-", so "ui-tabs" does not stand inside "ui-tabs-indicator".
const IN_WORD = '[\\p{L}\\p{N}_-]'
const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
/** Whether `name` stands in `sentence` as whole words, in any case and across line breaks. */
const standsIn = (name, sentence) => new RegExp(`(?<!${IN_WORD})${name.trim().split(/\s+/).map(escape).join('\\s+')}(?!${IN_WORD})`, 'iu').test(sentence)

let manifestIndex
function uiSdkIndex() {
  if (manifestIndex) return manifestIndex
  const byPath = new Map()
  const byTag = new Map()
  for (const mod of readCustomElements().modules ?? []) {
    byPath.set(mod.path, mod)
    for (const decl of mod.declarations ?? []) {
      if (decl.tagName) byTag.set(decl.tagName, mod)
    }
  }
  manifestIndex = { byPath, byTag }
  return manifestIndex
}

/** Every element, attribute, attribute="value", public property, event and data-* hook a part's element and imports have in UI SDK. */
export function elementThings(element, imports = []) {
  const { byPath, byTag } = uiSdkIndex()
  const mods = new Set()
  if (byTag.has(element)) mods.add(byTag.get(element))
  for (const imp of imports ?? []) {
    const mod = byPath.get(`dist/entries/${imp}.js`)
    if (mod) mods.add(mod)
  }
  const things = new Set()
  for (const mod of mods) {
    for (const decl of mod.declarations ?? []) {
      if (decl.tagName) things.add(decl.tagName)
      for (const attr of decl.attributes ?? []) {
        things.add(attr.name)
        for (const [, val] of (attr.type?.text ?? '').matchAll(/["']([^"']+)["']/g)) {
          things.add(`${attr.name}="${val}"`)
        }
      }
      for (const member of decl.members ?? []) {
        if (member.privacy !== 'private') things.add(member.name)
      }
      for (const ev of decl.events ?? []) things.add(ev.name)
      for (const [, hook] of (decl.description ?? '').matchAll(/`(data-[a-z0-9-]+)`/g)) {
        things.add(hook)
      }
    }
  }
  return things
}

const rowNames = (row) => (row.case ? [row.name.trim()] : row.name.split(',').map((s) => s.trim()))

/** What is wrong with a part's "notCovered" and the prose beside it, in one sentence; empty when nothing is. */
export function notCoveredWrong(json, css) {
  const list = json.notCovered === undefined ? [] : json.notCovered
  const okRow = (x) =>
    x &&
    typeof x === 'object' &&
    Object.keys(x).every((k) => k === 'name' || k === 'why' || k === 'case') &&
    [x.name, x.why].every((v) => typeof v === 'string' && v.trim()) &&
    (x.case === undefined || x.case === true)
  if (!(Array.isArray(list) && list.every(okRow)))
    return 'part.json "notCovered" must be a list of { name, why } (with optional case: true): what of its library element the part does not style or prove, or a case it does not cover, and why'
  for (const row of list) {
    if (!rowNames(row).every(Boolean)) return `part.json "notCovered" row "${row.name}" has an empty name`
  }
  // Two names are one when they differ only in case or spacing.
  const same = (n) => n.trim().split(/\s+/).join(' ').toLowerCase()
  const seen = new Set()
  for (const row of list) {
    for (const n of rowNames(row)) {
      const key = same(n)
      if (seen.has(key)) return `part.json "notCovered" names "${n}" twice`
      seen.add(key)
    }
  }
  const things = elementThings(json.element, json.imports)
  for (const row of list) {
    if (row.case) continue
    for (const n of rowNames(row)) {
      if (!things.has(n)) {
        if (n === row.name.trim())
          return `part.json "notCovered" row "${row.name}" is not something <${json.element}> has; name something the element has, or set "case": true if it is a case`
        return `part.json "notCovered" row "${row.name}" names "${n}", which <${json.element}> does not have; name something the element has, or set "case": true if it is a case`
      }
    }
  }
  const notes = [...css.matchAll(/\/\*([\s\S]*?)\*\//g)].map((m) => m[1]).join(' ')
  for (const [where, prose] of [['part.json "summary"', json.summary ?? ''], ["part.css's notes", notes]]) {
    for (const sentence of prose.replace(/\s+/g, ' ').split(/(?<=[.!?])\s+/)) {
      if (NOT_COVERED.test(sentence) && !list.some((x) => rowNames(x).some((n) => standsIn(n, sentence))))
        return `${where} says something is not covered ("${sentence.trim()}"), and part.json "notCovered" names none of it: what a part does not cover is a row of "notCovered", printed under the part`
    }
  }
  return ''
}

// An example is markup only: looks live in part.css, behaviour in demo.mjs.
const EXAMPLE_RULES = [
  [/<style\b/i, 'a <style> element; the look belongs in part.css'],
  [/<script\b/i, 'a <script> element; behaviour belongs in demo.mjs'],
  [/<[^>]*\sstyle\s*=/i, 'a style= attribute; the look belongs in part.css'],
  [/<[^>]*\son[a-z]+\s*=/i, 'an on*= handler; behaviour belongs in demo.mjs'],
  [/<font\b|<[^>]*\s(bgcolor|color|text|link|vlink|alink|background)\s*=/i, 'a presentational colour; the look belongs in part.css'],
  [/<(canvas|iframe|video|audio|object|embed)\b/i, 'an element the check cannot read; draw with markup, inline SVG or an <img>'],
]

function firstDeclaredShadowRootLine(markup) {
  // The showroom puts each example inside an HTML div. The parser keeps declarations as templates.
  const stage = defaultTreeAdapter.createElement('div', html.NS.HTML, [])
  // The no-script proof reads the same page with scripting disabled.
  const pending = [true, false].map((scriptingEnabled) => parseFragment(stage, markup, { sourceCodeLocationInfo: true, scriptingEnabled }))
  let firstLine = Infinity
  while (pending.length) {
    const node = pending.pop()
    if (node.tagName === 'template' && node.namespaceURI === html.NS.HTML) {
      pending.push(node.content)
      // A noscript element cannot host a shadow root.
      if (node.parentNode?.tagName === 'noscript') continue
      const mode = node.attrs.find(({ name }) => name === 'shadowrootmode')?.value.toLowerCase()
      if (mode === 'open' || mode === 'closed') firstLine = Math.min(firstLine, node.sourceCodeLocation.startTag.startLine)
    }
    for (const child of node.childNodes ?? []) pending.push(child)
  }
  return firstLine
}

/** The first line of an example that breaks a markup rule, or null. */
export function lintExample(markup) {
  const shadowRootLine = firstDeclaredShadowRootLine(markup)
  const lines = markup.split(/\r\n?|\n/)
  for (let i = 0; i < lines.length; i++) {
    if (i + 1 === shadowRootLine) return { line: shadowRootLine, why: 'a declared shadow root; the check reads the stage, not inside a shadow root' }
    for (const [re, why] of EXAMPLE_RULES) if (re.test(lines[i])) return { line: i + 1, why }
  }
  return null
}

/** sha256 over named contents, order-independent of the caller. */
export function hashFiles(entries) {
  const h = createHash('sha256')
  for (const [name, body] of [...entries].sort((a, b) => (a[0] < b[0] ? -1 : 1))) h.update(name).update('\0').update(body).update('\0')
  return h.digest('hex').slice(0, 16)
}
