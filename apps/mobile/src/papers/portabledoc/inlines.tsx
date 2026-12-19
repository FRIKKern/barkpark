// Inline renderer — the RN sibling of js/packages/react/src/inline.tsx's
// renderInline/renderInlines/applyMarks, emitting nested <Text> runs instead
// of HTML strings. Traversal semantics mirror the reference:
//
//   • a bare string/number leaf renders as plain text (no extra wrapper),
//   • `text` nodes fold their marks right-to-left (first mark outermost),
//   • a bare ARRAY inline node recurses into its children (the shallow
//     `content: [[{text…}]]` authoring shape),
//   • `code` marks are leaf-only (only wrap still-bare text), and a `code`
//     NODE is a text leaf — `value` or its children flattened to plain text,
//   • unknown marks pass through unwrapped, unknown inline nodes degrade to
//     their children (else nothing) — the apply_mark / renderInline
//     catch-alls,
//   • links tap-open via Linking, gated by openableUrl (the safeUrl twin);
//     an unsafe href renders the label as plain accent text, never a tap.
//
// Everything here is a PURE function returning ReactNodes — no hooks — so the
// jest suite can walk rendered trees without a native host.
import type { ReactElement, ReactNode } from 'react'
import { Linking, Text, type StyleProp, type TextStyle } from 'react-native'

import type { Theme } from '../../ui/theme'
import { scale } from '../../ui/typography'
import { chromeWord } from './chrome'
import { cutInline, isInlineWrapper } from './inline-depth'
import { canonicalMark, type MarkName } from './marks.gen'
import { MAX_DEPTH, asList, isMap, markAttr, markName, openableUrl, str, type Inline } from './model'

/** Which typographic voice the same tree speaks in. `paper` is the reader's
 * serif document register; `chat` is the transcript's sans register (charter
 * D22). Declared HERE rather than in blocks.tsx so inline styling can be
 * register-aware without a module cycle; blocks.tsx re-exports it, so every
 * existing `import { BlockRegister } from './blocks'` still resolves. */
export type BlockRegister = 'paper' | 'chat'

export interface InlineCtx {
  theme: Theme
  /** Defaults to 'paper'. */
  register?: BlockRegister
  locale?: string
}

const MONO_FONT = 'monospace' // Android; the reader is Android-first (bpspike)

/**
 * Inline `code` runs. The register matters: on the PAPER surface a code span
 * sits on the reader's page and `surface` (#ffffff on the light page) reads as
 * a raised chip. In a CHAT turn the same #ffffff lands on the transcript
 * background and the span goes near-invisible — while fenced code two lines
 * below paints on `codeBg` (#eef1ef). Threading the register makes the inline
 * span agree with the fence: ONE code surface per register, not two.
 *
 * Exported so the register binding is REACHABLE by jest — inlined in the mark
 * folder it would be unpinnable.
 */
export function inlineCodeStyle(ctx: InlineCtx): TextStyle {
  const chat = (ctx.register ?? 'paper') === 'chat'
  const theme = ctx.theme
  return {
    fontFamily: MONO_FONT,
    // NESTED RUN: size only, no lead. An inline code span lives inside a
    // paragraph — giving it its own lineHeight would fight the paragraph's
    // line box and make prose containing code jump. `sm.fontSize` is the
    // token; the lead stays the parent's.
    fontSize: scale.sm.fontSize,
    backgroundColor: chat ? theme.codeBg : theme.surface,
    color: chat ? theme.codeFg : theme.text,
  }
}

function openLink(url: string): void {
  Linking.openURL(url).catch(() => {
    // Honest no-op: a link that cannot open must never crash the reader.
  })
}

function linkText(key: number | string, href: string, label: ReactNode, theme: Theme): ReactElement {
  const url = openableUrl(href)
  const style: StyleProp<TextStyle> = { color: theme.accent, textDecorationLine: 'underline' }
  if (url === undefined) {
    // Unsafe/relative href: label stays visible (never vanishes), not tappable.
    return (
      <Text key={key} style={style}>
        {label}
      </Text>
    )
  }
  return (
    <Text key={key} style={style} onPress={() => openLink(url)}>
      {label}
    </Text>
  )
}

/** How one mark draws around the run built so far (`bare`: still the un-wrapped
 * leaf). It returns the wrapped run, or null to leave the run as it is. */
type MarkArm = (
  acc: ReactNode,
  m: unknown,
  key: number,
  ctx: InlineCtx,
  bare: boolean,
) => ReactElement | null

function textRun(key: number, style: TextStyle, acc: ReactNode): ReactElement {
  return (
    <Text key={key} style={style}>
      {acc}
    </Text>
  )
}

const styled =
  (style: TextStyle): MarkArm =>
  (acc, _m, key) =>
    textRun(key, style, acc)

// Draws nothing: the text shows as it is. This renderer does not draw these
// marks yet (the web reference and the server do).
const asIs: MarkArm = () => null

/** One arm per mark in the generated table (./marks.gen, from the block spec).
 * A mark added to the spec and not drawn here fails the type check. */
const MARK_ARMS = {
  strong: styled({ fontWeight: 'bold' }),
  em: styled({ fontStyle: 'italic' }),
  underline: styled({ textDecorationLine: 'underline' }),
  strike: styled({ textDecorationLine: 'line-through' }),
  // Leaf-only: only wraps still-bare text, per the reference apply_mark.
  code: (acc, _m, key, ctx, bare) => (bare ? textRun(key, inlineCodeStyle(ctx), acc) : null),
  highlight: asIs,
  sub: asIs,
  sup: asIs,
  link: (acc, m, key, ctx) => linkText(key, markAttr(m, 'href'), acc, ctx.theme),
  wikilink: asIs,
  blockref: asIs,
  tag: asIs,
  valueref: asIs,
} satisfies Record<MarkName, MarkArm>

/** Fold a mark list around a rendered leaf, right-to-left so the FIRST mark
 * ends up outermost — mirrors inline.tsx applyMarks. An unknown mark passes
 * through with no wrapper (apply_mark catch-all). */
function applyMarks(key: number, leaf: ReactNode, marks: unknown[], ctx: InlineCtx): ReactNode {
  let acc = leaf
  let bare = true // code is leaf-only, per the reference apply_mark
  for (let i = marks.length - 1; i >= 0; i--) {
    const m = marks[i]
    const mark = canonicalMark(markName(m))
    const drawn = mark === undefined ? null : MARK_ARMS[mark](acc, m, key, ctx, bare)
    if (drawn !== null) {
      acc = drawn
      bare = false
    }
  }
  return acc
}

/** Flatten an inline subtree to its concatenated PLAIN text — the inlineText
 * twin (inline.tsx:389). Used by the `code` leaf, whose children fold to text
 * rather than to nested markup. */
function inlineText(nodes: unknown): string {
  let text = ''
  const stack: [unknown, boolean][] = [[nodes, false]]
  while (stack.length) {
    const [n, inList] = stack.pop()!
    if (typeof n === 'string' || typeof n === 'number') text += String(n)
    else if (Array.isArray(n)) for (let i = n.length - 1; i >= 0; i--) stack.push([n[i], true])
    else if (inList && isMap(n)) {
      const leaf = str(n.value)
      if (leaf) text += leaf
      else stack.push([n.children, false])
    }
  }
  return text
}

/** Render one inline node. Mirrors inline.tsx renderInline's dispatch. */
export function renderInlineNode(node: Inline, ctx: InlineCtx, key: number, depth = 0): ReactNode {
  // A wrapper at the depth limit or past it keeps its words, then the notice
  // (inline-depth.ts); a leaf there is drawn as usual.
  if (depth >= MAX_DEPTH && isInlineWrapper(node))
    return cutInline(node, depth, chromeWord(ctx.locale, 'Nested too deep to show'))
  if (typeof node === 'string') return node
  if (typeof node === 'number') return String(node)
  // A bare ARRAY where an inline node was expected (`content: [[{text…}]]` —
  // flattened one level too shallow by an upstream author path). react wraps it
  // in a span and recurses (inline.tsx:407) and Elixir composes it into a
  // PdText (inline.ex:186 `compose_inline(l) when is_list(l)`); RN returned
  // null and the text VANISHED. Recurse into the array inside a keyed <Text>,
  // the RN equivalent of the reference's bare wrapper span.
  if (Array.isArray(node)) {
    return <Text key={key}>{renderInlineNodes(node, ctx, depth + 1)}</Text>
  }
  if (!isMap(node)) return null

  const theme = ctx.theme
  switch (str(node.type)) {
    case 'text': {
      const value = str(node.value)
      const marks = asList(node.marks)
      // The marks that fit under the depth limit are drawn; past them the word is
      // kept and the notice follows (inline-depth.ts).
      const fit = Math.max(MAX_DEPTH - depth, 0)
      if (marks.length > fit)
        return (
          <Text key={key}>
            {applyMarks(key, value, marks.slice(0, fit), ctx)}
            {' ' + chromeWord(ctx.locale, 'Nested too deep to show')}
          </Text>
        )
      return marks.length ? applyMarks(key, value, marks, ctx) : value
    }
    case 'strong':
    case 'bold':
      return (
        <Text key={key} style={{ fontWeight: 'bold' }}>
          {renderInlineNodes(node.children, ctx, depth + 1)}
        </Text>
      )
    case 'em':
    case 'italic':
      return (
        <Text key={key} style={{ fontStyle: 'italic' }}>
          {renderInlineNodes(node.children, ctx, depth + 1)}
        </Text>
      )
    case 'underline':
      return (
        <Text key={key} style={{ textDecorationLine: 'underline' }}>
          {renderInlineNodes(node.children, ctx, depth + 1)}
        </Text>
      )
    case 'strike':
    case 's':
    case 'strikethrough':
      return (
        <Text key={key} style={{ textDecorationLine: 'line-through' }}>
          {renderInlineNodes(node.children, ctx, depth + 1)}
        </Text>
      )
    case 'code':
      // Inline code is a TEXT leaf (inline.tsx:435): an author-persisted
      // `children` shape with no flat `value` folds to its CONCATENATED text,
      // never to nested markup — so a bold child inside a code span stays plain
      // monospace, exactly as the `value` path renders. `value` still wins.
      return (
        <Text key={key} style={inlineCodeStyle(ctx)}>
          {str(node.value) || inlineText(node.children)}
        </Text>
      )
    case 'link':
      return linkText(key, str(node.href), renderInlineNodes(node.children, ctx, depth + 1), theme)
    case 'wikilink': {
      // Unresolved on mobile (no resolver): render the alias/children/target
      // label, dashed-underlined like the web's bp-wikilink--unresolved.
      const alias = str(node.alias)
      const kids = asList(node.children)
      const label: ReactNode =
        alias !== '' ? alias : kids.length ? renderInlineNodes(kids, ctx, depth + 1) : str(node.target)
      return (
        <Text key={key} style={{ color: theme.accent, textDecorationLine: 'underline' }}>
          {label}
        </Text>
      )
    }
    case 'blockref':
      return (
        <Text key={key} style={{ color: theme.textMuted }}>
          {'^' + str(node.anchor)}
        </Text>
      )
    case 'tag':
      return (
        <Text key={key} style={{ color: theme.accent }}>
          {'#' + str(node.name)}
        </Text>
      )
    case 'valueref': {
      // Without a resolver, mirror the reference's dangling leg: fallback text.
      const resolved = typeof node.resolved === 'string' && node.resolved !== '' ? node.resolved : undefined
      return <Text key={key}>{resolved ?? str(node.fallback)}</Text>
    }
    default: {
      // Unknown inline → degrade to its children when present, else nothing.
      const kids = asList(node.children)
      return kids.length ? renderInlineNodes(kids, ctx, depth + 1) : null
    }
  }
}

/** Render an inline-node array (or scalar) to ReactNodes — the renderInlines
 * twin. Callers place the result inside a styled <Text> block. */
export function renderInlineNodes(nodes: unknown, ctx: InlineCtx, depth = 0): ReactNode {
  if (typeof nodes === 'string') return nodes
  if (typeof nodes === 'number') return String(nodes)
  if (!Array.isArray(nodes)) return null
  return nodes.map((n, i) => renderInlineNode(n as Inline, ctx, i, depth))
}
