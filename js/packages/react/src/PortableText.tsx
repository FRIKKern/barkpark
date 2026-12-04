'use client'

// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { createElement, Fragment } from 'react'
import type { ComponentType, ReactElement, ReactNode } from 'react'

/** A single inline text run within a {@link PortableTextBlock}. */
export interface PortableTextSpan {
  _type: 'span'
  _key?: string
  text: string
  /** Mark keys — may be either a built-in style (e.g. `'strong'`) or a {@link PortableTextMarkDef} key. */
  marks?: string[]
}

/**
 * Definition for a custom mark (e.g. a link). Referenced by `span.marks`
 * via `_key`; the concrete mark type + attributes live on this record.
 */
export interface PortableTextMarkDef {
  _type: string
  _key: string
  [k: string]: unknown
}

/**
 * A block-level node. Standard styles (`normal`, `h1`…`h6`, `blockquote`) map
 * to default HTML tags; override via {@link PortableTextComponents}.`block`.
 */
export interface PortableTextBlock {
  _type: 'block'
  _key?: string
  style?: string
  /** Text spans. A child with any other `_type` is an inline object, rendered
   * via {@link PortableTextComponents}.`types` with `isInline: true`. */
  children: PortableTextSpan[]
  markDefs?: PortableTextMarkDef[]
  listItem?: 'bullet' | 'number'
  level?: number
}

/** Any non-`'block'` node — rendered via {@link PortableTextComponents}.`types`. */
export interface CustomBlock {
  _type: string
  _key?: string
  [k: string]: unknown
}

export type PortableTextNode = PortableTextBlock | CustomBlock

/**
 * Component overrides for {@link PortableText}. Each section is optional; any
 * node/mark type without a matching component falls back to `unknownBlockStyle`
 * / `unknownMark` / `unknownType`, or a default HTML tag.
 */
export interface PortableTextComponents {
  block?: Partial<Record<string, ComponentType<{ children: ReactNode; value: PortableTextBlock }>>>
  mark?: Partial<
    Record<string, ComponentType<{ children: ReactNode; value?: unknown; markType: string }>>
  >
  types?: Partial<Record<string, ComponentType<{ value: CustomBlock; isInline?: boolean }>>>
  /** Keyed by `listItem` type. A type other than bullet/number without an
   * entry renders as `<ul>` and is reported to `onMissingComponent`. */
  list?: Partial<Record<string, ComponentType<{ children: ReactNode }>>>
  listItem?: Partial<
    Record<string, ComponentType<{ children: ReactNode; value: PortableTextBlock }>>
  >
  unknownMark?: ComponentType<{ children: ReactNode; markType: string }>
  unknownBlockStyle?: ComponentType<{ children: ReactNode; value: PortableTextBlock }>
  unknownType?: ComponentType<{ value: CustomBlock; isInline?: boolean }>
  /**
   * Renders a soft line break — a `\n` inside a span's text. Defaults to a
   * `<br/>` (the Portable Text convention). Pass `false` to keep newlines as
   * raw text (they then collapse under normal HTML whitespace rules).
   */
  hardBreak?: ComponentType | false
}

/** Props for {@link PortableText}. */
export interface PortableTextProps {
  /** A single Portable Text node or an array of them. Nullish (`null`/`undefined`) renders nothing. */
  value: PortableTextNode[] | PortableTextNode | null | undefined
  /** Component overrides for blocks, marks, lists, and custom types. */
  components?: PortableTextComponents
  /** Called once per unknown block style / mark type / custom `_type` encountered during render. */
  onMissingComponent?: (nodeOrMark: { _type: string; markType?: string }) => void
}

type Miss = (n: { _type: string; markType?: string }) => void

const BLOCK_TAGS: Record<string, string> = {
  normal: 'p',
  h1: 'h1',
  h2: 'h2',
  h3: 'h3',
  h4: 'h4',
  h5: 'h5',
  h6: 'h6',
  blockquote: 'blockquote',
}

const MARK_TAGS: Record<string, string> = {
  strong: 'strong',
  em: 'em',
  code: 'code',
  underline: 'u',
  'strike-through': 's',
}

function findDef(
  defs: PortableTextMarkDef[] | undefined,
  key: string,
): PortableTextMarkDef | undefined {
  if (!defs) return undefined
  for (let i = 0; i < defs.length; i++) {
    const d = defs[i]
    if (d && d._key === key) return d
  }
  return undefined
}

// Portable Text represents a soft line break as a `\n` inside a span's text.
// Match the reference renderer: split on `\n` and insert a hard-break element
// between the segments (default `<br/>`; opt out with `components.hardBreak =
// false`). Text without a newline — the common case — passes through untouched.
function renderText(text: string, components: PortableTextComponents): ReactNode {
  if (typeof text !== 'string' || components.hardBreak === false || !text.includes('\n')) {
    return text
  }
  const HardBreak = components.hardBreak
  const parts = text.split('\n')
  const out: ReactNode[] = []
  for (let i = 0; i < parts.length; i++) {
    if (i > 0) {
      out.push(
        HardBreak
          ? createElement(HardBreak, { key: `br${i}` })
          : createElement('br', { key: `br${i}` }),
      )
    }
    if (parts[i]) out.push(parts[i])
  }
  return out
}

function renderSpan(
  span: PortableTextSpan,
  block: PortableTextBlock,
  components: PortableTextComponents,
  miss: Miss | undefined,
  idx: number,
): ReactNode {
  let node: ReactNode = renderText(span.text, components)
  const marks = span.marks
  if (marks && marks.length) {
    for (let i = marks.length - 1; i >= 0; i--) {
      const m = marks[i]
      if (!m) continue
      const def = findDef(block.markDefs, m)
      const markType = def ? def._type : m
      const userC = components.mark && components.mark[markType]
      const tag = MARK_TAGS[markType]
      if (userC) {
        node = createElement(userC, { value: def, markType, children: node })
      } else if (tag) {
        node = createElement(tag, null, node)
      } else if (components.unknownMark) {
        if (miss) miss({ _type: markType, markType })
        node = createElement(components.unknownMark, { markType, children: node })
      } else {
        if (miss) miss({ _type: markType, markType })
      }
    }
  }
  return createElement(Fragment, { key: span._key ?? idx }, node)
}

function renderChildren(
  block: PortableTextBlock,
  components: PortableTextComponents,
  miss: Miss | undefined,
): ReactNode[] {
  // `children` is typed as required, but loosely-typed query/migration data can
  // omit it (or supply a non-array) — guard so a malformed block renders empty
  // rather than throwing `undefined.map` and taking down the whole render.
  const kids = Array.isArray(block.children) ? block.children : []
  return kids.map((s, i) => {
    const t: unknown = s._type
    return t && t !== 'span'
      ? renderType(s as unknown as CustomBlock, components, miss, i, true)
      : renderSpan(s, block, components, miss, i)
  })
}

function renderBlock(
  node: PortableTextBlock,
  components: PortableTextComponents,
  miss: Miss | undefined,
  idx: number,
): ReactElement {
  const style = node.style ?? 'normal'
  const key = node._key ?? String(idx)
  const children = renderChildren(node, components, miss)
  const userC = components.block && components.block[style]
  if (userC) return createElement(userC, { value: node, key, children })
  const tag = BLOCK_TAGS[style]
  if (tag) return createElement(tag, { key }, children)
  if (miss) miss({ _type: style })
  const fallback = components.unknownBlockStyle
  if (fallback) return createElement(fallback, { value: node, key, children })
  return createElement('p', { key }, children)
}

// `level` is used as an array length (`stack.length = lvl`), so it MUST be a
// non-negative integer. `Math.max` alone only clamps the lower bound and
// coerces numeric strings — a fractional (`1.5`) or non-numeric (`"abc"` → NaN)
// `level` would slip through and throw `RangeError: Invalid array length`,
// crashing the entire PortableText render. Floor to an integer ≥ 1.
function levelOf(block: PortableTextBlock): number {
  const raw = Number(block.level)
  return Number.isFinite(raw) ? Math.max(1, Math.floor(raw)) : 1
}

// Renders a run of list blocks (see PortableText) as nested lists, as
// @portabletext/toolkit does. Items nest by their 1-based `level`: a level-N
// item becomes a child of the most recent shallower item; missing/zero levels
// render flat (level 1). Each item's children split into one sub-list per
// consecutive `listItem` type, so a numbered level 2 under a bullet renders
// ul > li > ol. Custom `components.list`/`listItem` apply at every level; a
// type other than bullet/number with no `components.list` entry renders as
// <ul> and is reported to onMissingComponent.
function renderNestedList(
  blocks: PortableTextBlock[],
  components: PortableTextComponents,
  miss: Miss | undefined,
  key: string,
): ReactElement[] {
  // A parent's children, split into one list per consecutive `listItem` type.
  type TList = { type: string; items: TNode[] }
  type TNode = { block: PortableTextBlock; lists: TList[] }
  const roots: TList[] = []
  const stack: TNode[] = [] // stack[k] = the open node at level k+1

  for (const block of blocks) {
    const lvl = levelOf(block)
    const type = block.listItem as string
    const tnode: TNode = { block, lists: [] }
    if (stack.length > lvl - 1) stack.length = lvl - 1
    const lists = stack.at(-1)?.lists ?? roots
    const last = lists.at(-1)
    if (last?.type === type) last.items.push(tnode)
    else lists.push({ type, items: [tnode] })
    stack[lvl - 1] = tnode
    stack.length = lvl
  }

  const renderLists = (lists: TList[], lkey: string): ReactElement[] =>
    lists.map(({ type, items }, n) => {
      const k = `${lkey}~${n}`
      const lis = items.map((tnode, j) => {
        const liKey = tnode.block._key ?? `${k}-${j}`
        const liChildren: ReactNode[] = [
          ...renderChildren(tnode.block, components, miss),
          ...renderLists(tnode.lists, `${liKey}s`),
        ]
        const userLi = components.listItem?.[type]
        if (userLi)
          return createElement(userLi, { value: tnode.block, key: liKey, children: liChildren })
        return createElement('li', { key: liKey }, liChildren)
      })
      const userList = components.list?.[type]
      if (userList) return createElement(userList, { key: k, children: lis })
      if (type !== 'bullet' && type !== 'number') miss?.({ _type: type })
      return createElement(type === 'number' ? 'ol' : 'ul', { key: k }, lis)
    })

  return renderLists(roots, key)
}

function renderType(
  node: CustomBlock,
  components: PortableTextComponents,
  miss: Miss | undefined,
  idx: number,
  isInline = false,
): ReactElement | null {
  const key = node._key ?? String(idx)
  const userC = components.types && components.types[node._type]
  if (userC) return createElement(userC, { value: node, key, isInline })
  if (miss) miss({ _type: node._type })
  if (components.unknownType)
    return createElement(components.unknownType, { value: node, key, isInline })
  return null
}

/**
 * Renders a Portable Text value to React elements.
 *
 * Consecutive list blocks are grouped into a single `<ul>` / `<ol>`, deeper
 * levels nested inside their parent item, whatever their `listItem` type.
 * Newlines inside a span render as `<br/>` (override with
 * `components.hardBreak`, or `false` to disable). Unknown block styles,
 * mark types, and custom `_type`s fall back to optional `unknownBlockStyle` /
 * `unknownMark` / `unknownType` components, or sensible default HTML.
 *
 * @param props — {@link PortableTextProps}
 * @returns A React fragment wrapping the rendered nodes.
 *
 * @example
 * import { PortableText } from '@barkpark/react'
 *
 * <PortableText
 *   value={post.body}
 *   components={{
 *     mark: {
 *       link: ({ value, children }) => (
 *         <a href={(value as { href: string }).href}>{children}</a>
 *       ),
 *     },
 *     types: {
 *       image: ({ value }) => <img src={(value as { url: string }).url} />,
 *     },
 *   }}
 * />
 */
export function PortableText(props: PortableTextProps): ReactElement {
  const value = Array.isArray(props.value) ? props.value : [props.value]
  const components = props.components ?? {}
  const miss = props.onMissingComponent
  const out: ReactElement[] = []
  let i = 0
  while (i < value.length) {
    const node = value[i]
    if (!node) {
      i++
      continue
    }
    if (node._type !== 'block') {
      const r = renderType(node as CustomBlock, components, miss, i)
      if (r) out.push(r)
      i++
      continue
    }
    const blk = node as PortableTextBlock
    if (blk.listItem) {
      // One run holds every following list block that is nested (level > 1)
      // or level 1 of the run's own type; a level-1 item of another type
      // starts the next run, a sibling list.
      const blocks: PortableTextBlock[] = []
      const startKey = blk._key ?? String(i)
      while (i < value.length) {
        const n = value[i] as PortableTextBlock | undefined
        if (
          !n ||
          n._type !== 'block' ||
          !n.listItem ||
          (n.listItem !== blk.listItem && levelOf(n) < 2)
        )
          break
        blocks.push(n)
        i++
      }
      out.push(...renderNestedList(blocks, components, miss, startKey))
      continue
    }
    out.push(renderBlock(blk, components, miss, i))
    i++
  }
  return createElement(Fragment, null, out)
}
