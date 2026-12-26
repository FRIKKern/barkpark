// PortableDoc model + coercion spine — the RN sibling of
// js/packages/react/src/inline.tsx's shared helpers (str / num / asList /
// isMap / safeUrl) and the traversal LAWS the reference renderer encodes:
//
//   • paragraphInline (the content||text fallback law, charter D12): a
//     non-empty `content` inline array wins; otherwise the bare `text`
//     string. The 16/16 capstone headings persist the `content[]` shape —
//     reading `text` alone renders them EMPTY.
//   • headingLevel: 1|2|3 (number or string), anything else → 2.
//   • normalizeListItem: a string item that parses as a JSON-encoded inline
//     array (the drifted `bullet_list` authoring shape) decodes to that
//     array; otherwise verbatim. Mirrors compose.ex normalize_list_item/1.
//   • itemInlines: the corpus additionally persists list items as MAPS with
//     their own `content[]`/`text` (1,774 of 2,431 live items scanned
//     2026-07-25) — those route through the same content||text law.
//
// This module is pure TS (no React, no react-native imports) so the jest
// suite exercises the laws directly.

export type Inline = string | number | ({ type: string } & Record<string, unknown>)

export type Block = { type: string } & Record<string, unknown>

/* ── scalar coercion (mirrors inline.tsx str / num / asList / isMap) ───────── */

export function str(v: unknown): string {
  if (typeof v === 'string') return v
  if (typeof v === 'number' && Number.isFinite(v)) return String(v)
  return ''
}

export function num(v: unknown): number | undefined {
  if (typeof v === 'number') return Number.isFinite(v) && v > 0 ? v : undefined
  if (typeof v === 'string') {
    const n = Number.parseFloat(v)
    return Number.isFinite(n) && n > 0 ? n : undefined
  }
  return undefined
}

export function asList<T = unknown>(v: unknown): T[] {
  return Array.isArray(v) ? (v as T[]) : []
}

export function isMap(v: unknown): v is Record<string, unknown> {
  return !!v && typeof v === 'object' && !Array.isArray(v)
}

/* ── URL gate (mirrors inline.tsx safeUrl; RN opens instead of hrefs) ──────── */

const ALLOWED_SCHEME = /^(?:https?|mailto|tel):/i

/** A tappable-safe URL or undefined. Narrower than the web twin: RN has no
 * in-doc anchor navigation, so only absolute http(s)/mailto/tel URLs are
 * openable; everything else (javascript:, data:, relative, #anchor) is inert
 * text — never a tap target. */
export function openableUrl(href: unknown): string | undefined {
  if (typeof href !== 'string') return undefined
  const trimmed = href.replace(/^[\x00-\x20]+/, '')
  return ALLOWED_SCHEME.test(trimmed) ? trimmed : undefined
}

/* ── the content||text fallback law (D12) ──────────────────────────────────── */

/** Paragraph/heading/callout/pullquote/ingress/blockquote body: a non-empty
 * `content` inline array, else the bare `text` string, else []. The exact
 * paragraphInline law from blocks/core.ts. */
export function paragraphInline(b: Record<string, unknown>): Inline[] | string {
  const content = b.content
  if (Array.isArray(content) && content.length) return content as Inline[]
  const text = str(b.text)
  return text !== '' ? text : []
}

/* ── the blank-paragraph test (#36585) ─────────────────────────────────────────
 * A MIRROR, line for line, of isBlankParagraphRun / isBlankParagraphNode in
 * js/packages/react/src/blocks/core.ts (the `paragraph` emitter returns '' when
 * it holds). Neither @barkpark/react nor @barkpark/core exports it, so it is
 * copied here; __tests__/emptyParagraph.test.tsx runs every case through the
 * built @barkpark/react too and reds if the two disagree.
 *
 * An empty paragraph is an editor scaffold (Enter, Enter), not reader content:
 * web, email, CLI, TUI and React all render it as nothing, in any position.
 * Only a run of UNMARKED whitespace text leaves and own line breaks is blank; a
 * number, any other inline type, any other marked run, or a leaf with prose under
 * `value` or legacy `text` keeps the paragraph. */
function textLeafValue(n: Record<string, unknown>): string {
  return str(n.value) || str(n.text)
}

const DRAWS_OWN_WORDS = ['wikilink', 'blockref', 'tag', 'valueref']

/** The writer's own line break, line for line isOwnLineBreak in
 * js/packages/react/src/inline.tsx: the text is exactly "\n" and carries the
 * object mark `br`, and no mark that draws words of its own. */
export function isOwnLineBreak(node: Record<string, unknown>): boolean {
  const marks = asList(node.marks)
  return (
    node.value === '\n' &&
    marks.some((m) => isMap(m) && m.type === 'br') &&
    !marks.some((m) => DRAWS_OWN_WORDS.includes(markName(m)))
  )
}

export function isBlankParagraphRun(nodes: unknown, depth = 0): boolean {
  if (typeof nodes === 'string') return nodes.trim() === ''
  if (!Array.isArray(nodes)) return false
  return nodes.every((n) => isBlankParagraphNode(n, depth))
}

/** A `paragraph` block whose body is blank by isBlankParagraphRun: it renders
 * nothing (core-prose paragraphOrNothing). The chat transcript asks this too,
 * so a turn of nothing but blank paragraphs never enters the blocks path
 * (ChatSessionScreen anyRenderableBlocks). */
export function isBlankParagraphBlock(b: Record<string, unknown>): boolean {
  return b.type === 'paragraph' && isBlankParagraphRun(paragraphInline(b))
}

function isBlankParagraphNode(n: unknown, depth: number): boolean {
  if (depth >= MAX_DEPTH) return false
  if (typeof n === 'string') return n.trim() === ''
  if (typeof n === 'number') return false // renders its digits
  if (Array.isArray(n)) return isBlankParagraphRun(n, depth + 1) // shallow-flattened shape
  if (!isMap(n)) return true // null/bool render nothing
  if (str(n.type) === 'text' && isOwnLineBreak(n)) return true // breaks around no words
  return str(n.type) === 'text' && asList(n.marks).length === 0 && textLeafValue(n).trim() === ''
}

/** Heading level law from blocks/core.ts heading: 1|2|3 as number or string,
 * anything else (absent, 0, 7, junk) → 2. */
export function headingLevel(b: Record<string, unknown>): 1 | 2 | 3 {
  const raw = b.level
  if (raw === 1 || raw === '1') return 1
  if (raw === 3 || raw === '3') return 3
  return 2
}

/* ── list item normalization ───────────────────────────────────────────────── */

/** Decode a list item persisted as a JSON-encoded inline array (the drifted
 * `bullet_list` authoring shape) into that array; otherwise return verbatim.
 * Mirrors blocks/core.ts normalizeListItem. */
export function normalizeListItem(item: unknown): unknown {
  if (typeof item !== 'string') return item
  const trimmed = item.trim()
  if (!trimmed.startsWith('[')) return item
  try {
    const parsed: unknown = JSON.parse(trimmed)
    if (Array.isArray(parsed) && parsed.length > 0 && isMap(parsed[0])) return parsed
  } catch {
    // not JSON — keep the plain string
  }
  return item
}

/** The inline content of one list item, whatever authored shape it took:
 *  - array → inline nodes verbatim
 *  - string → JSON-decoded inline array, else the plain string
 *  - map → its own content||text (the DOMINANT live-corpus shape: 1,774 of
 *    2,431 items scanned 2026-07-25 are `{content:[…]}` maps)
 */
export function itemInlines(item: unknown): Inline[] | string {
  const normalized = normalizeListItem(item)
  if (Array.isArray(normalized)) return normalized as Inline[]
  if (typeof normalized === 'string') return normalized
  if (isMap(normalized)) return paragraphInline(normalized)
  if (typeof normalized === 'number') return String(normalized)
  return []
}

/* ── inline marks (mirrors inline.tsx markName/markAttr) ───────────────────── */

export function markName(m: unknown): string {
  if (typeof m === 'string') return m
  if (isMap(m)) return str(m.type)
  return ''
}

export function markAttr(m: unknown, key: string): string {
  if (!isMap(m)) return ''
  const attrs = isMap(m.attrs) ? m.attrs : undefined
  const v = (attrs && attrs[key]) ?? m[key]
  return typeof v === 'string' ? v : ''
}

export const MAX_DEPTH = 100

const LIST_TYPES = ['list', 'ordered-list', 'numbered_list', 'bulletList', 'bullet_list', 'bulleted-list', 'bulleted_list']

const BLOCK_SLOTS = new Map<string, string[][]>([
  ['section', [['blocks', '*']]],
  ['columns', [['columns', '*', '*']]],
  ['terminal', [['blocks', '*'], ['children', '*']]],
  ['expandable', [['blocks', '*'], ['children', '*']]],
  ['tabs', [['tabs', '*', 'blocks', '*']]],
  ['steps', [['steps', '*', 'blocks', '*'], ['steps', '*', 'children', '*']]],
  ['figure', [['child']]],
  ['card', [['slots', 'action', '*'], ['slots', 'body', '*'], ['slots', 'media', '*'], ['slots', 'title', '*']]],
  ['callout', [['slots', 'body', '*']]],
  ['note', [['slots', 'body', '*'], ['slots', 'label', '*'], ['slots', 'lead', '*']]],
  ['stage', [['slots', 'detail', '*'], ['slots', 'kind', '*'], ['slots', 'title', '*']]],
  ...LIST_TYPES.map((type): [string, string[][]] => [type, [['items', '*', 'children', '*']]]),
])

// Marks the notice block capDepth puts in place of a block past the depth
// limit, so a list item keeps it (blocks/core-prose.tsx). JSON can't carry a
// Symbol: a stored child with "capped": true is still dropped.
// task-a6a57717506de979; the reference marks it the same way
// (js/packages/react/src/list-children.ts, api render/block_depth.ex).
export const CAPPED = Symbol('capped')

export function capDepth(block: unknown, notice: string, depth = 0): unknown {
  if (!isMap(block)) return block
  if (depth >= MAX_DEPTH) return { type: 'paragraph', text: notice, [CAPPED]: true }
  return (BLOCK_SLOTS.get(str(block.type)) ?? []).reduce<unknown>(
    (capped, path) => updatePath(capped, path, (child) => capDepth(child, notice, depth + 1)),
    block,
  )
}

function updatePath(value: unknown, path: string[], fun: (v: unknown) => unknown): unknown {
  const [head, ...rest] = path
  if (head === undefined) return fun(value)
  if (head === '*') return Array.isArray(value) ? value.map((v) => updatePath(v, rest, fun)) : value
  return isMap(value) && head in value ? { ...value, [head]: updatePath(value[head], rest, fun) } : value
}
