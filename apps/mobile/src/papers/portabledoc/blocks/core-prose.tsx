// core-prose family — the prose band of react's core family (charter D49):
// heading + its three h-tag aliases, paragraph, eyebrow, byline, ingress,
// pullquote, list + its four authoring-drift aliases, numbered_list +
// ordered-list, callout, blockquote + quote, footnote. Every renderer is a PURE
// function (no hooks) so jest can walk the element trees without a native host.
import { Text, View } from 'react-native'

import type { Theme } from '../../../ui/theme'
import { roles, scale } from '../../../ui/typography'
import { renderInlineNodes } from '../inlines'
import {
  CAPPED,
  asList,
  headingLevel,
  isBlankParagraphBlock,
  isMap,
  itemInlines,
  paragraphInline,
  str,
  type Block,
} from '../model'
import { bodyText, spec, type BlockCtx, type Render } from '../register'

function isChat(ctx: BlockCtx): boolean {
  return (ctx.register ?? 'paper') === 'chat'
}

const heading: Render = (b, ctx, key) => {
  const level = headingLevel(b)
  const s = spec(ctx).heading[level]
  return (
    <Text
      key={key}
      accessibilityRole="header"
      style={{
        fontWeight: '700',
        ...s.step,
        marginTop: s.marginTop,
        marginBottom: 6,
        color: ctx.theme.text,
      }}
    >
      {renderInlineNodes(paragraphInline(b), ctx)}
    </Text>
  )
}

// The h1/h2/h3 authoring-drift aliases (charter D57). The level comes from the
// TYPE, not from `level`: SIX of the 18 drifted headings (1 h2 + all 5 h3s)
// carry no `level` key, so `h3: heading` alone would render them at
// headingLevel's default of 2. Spreading the level in makes the type
// authoritative — a contradicting stored `level` loses, which is the honest
// reading of an h-tag spelling. Each call returns a DISTINCT closure, so these
// three do NOT join the registry's function-identity alias tripwire.
const headingAtLevel = (level: 1 | 2 | 3): Render => (b, ctx, key) =>
  heading({ ...b, level }, ctx, key)

// These bytes are the anchor scaffy's add-block-type inserts after
// (scaffy/commands/add-block-type.scaffy, Edit 1/3). Keep them verbatim; the
// empty-paragraph gate lives in paragraphOrNothing below.
const paragraph: Render = (b, ctx, key) => (
  <Text key={key} style={[bodyText(ctx), { marginVertical: 6 }]}>
    {renderInlineNodes(paragraphInline(b), ctx)}
  </Text>
)

// An empty paragraph renders NOTHING: no element, no margins (#36585). It is an
// editor scaffold, and web, email, CLI, TUI and @barkpark/react all drop it in
// any position; the old empty <Text> painted a 6 + 6 pt gap here alone. The
// test is isBlankParagraphBlock (isBlankParagraphRun, the mirror of
// @barkpark/react's; model.ts), which the chat transcript shares.
// Registered as `paragraph` in coreProseRenderers.
const paragraphOrNothing: Render = (b, ctx, key) =>
  isBlankParagraphBlock(b) ? null : paragraph(b, ctx, key)

// Swept sibling of the heading/list content[] defect (the reference carries the
// same note): the eyebrow read `text` alone, so the 3 live eyebrows persisted as
// `{content:[…]}` rendered EMPTY. Routing it through the paragraphInline law
// leaves the `text` path byte-identical — the fallback only fires when `content`
// is absent or empty.
const eyebrow: Render = (b, ctx, key) => (
  <Text
    key={key}
    style={{
      ...scale.xs,
      fontWeight: '700',
      letterSpacing: 1.2,
      textTransform: 'uppercase',
      color: ctx.theme.accent,
      marginTop: 14,
      marginBottom: 2,
    }}
  >
    {renderInlineNodes(paragraphInline(b), ctx)}
  </Text>
)

const byline: Render = (b, ctx, key) => {
  const items = b.items
  const text = Array.isArray(items) ? items.map((i) => str(i)).join(' · ') : str(b.text)
  return (
    <Text key={key} style={{ ...scale.sm, color: ctx.theme.textMuted, marginVertical: 4 }}>
      {text}
    </Text>
  )
}

// The reader-synthesised pre-gate badge (#17199). Elixir's
// `Content.Papers.PreGateRegister.annotate/3` mints it into the block stream of a
// grandfathered Paper — never authored, never stored — so it arrives here like any
// other block and must not unknown-box. The web mark is a quiet caps-mono line
// under the byline rule; the native equivalent is the same eyebrow measure in the
// muted colour, switching to this file's existing warning hue (via calloutTone,
// so the badge introduces no new colour) on the ONE warning tone the register
// mints (`blank_header_cell`). Any other tone is neutral — the same two-value
// whitelist compose.ex applies, so a stray value can never pick a colour.
// `title` is a hover explanation the web has and a phone does not, so it is
// deliberately not rendered here.
const preGateBadge: Render = (b, ctx, key) => (
  <Text
    key={key}
    style={{
      ...scale.xs,
      letterSpacing: 1.2,
      textTransform: 'uppercase',
      color: str(b.tone) === 'warning' ? calloutTone(ctx.theme, 'warning') : ctx.theme.textMuted,
      marginBottom: 10,
    }}
  >
    {str(b.label)}
  </Text>
)

/* ── the two serif outliers, made register-aware (D50) ─────────────────────────
 * The paperIngress and paperPullquote tokens carry `fontFamily: 'serif'` ON THE
 * TOKEN. Reaching for either unconditionally painted a serif lede and a serif
 * pull quote inside CHAT turns — a probe-proven leak, and the one place the
 * register law was still broken after the split. The paper page keeps its airy
 * serif measures verbatim; in the transcript both fall back to the register's own
 * body step (`spec(ctx).body`, which IS the chat body measure there and carries
 * no face), keeping their IDENTITY in weight/italic/centring rather than in a
 * face the transcript never speaks. */

const ingress: Render = (b, ctx, key) => (
  <Text
    key={key}
    style={{
      ...(isChat(ctx) ? { ...spec(ctx).body, fontWeight: '600' as const } : roles.paperIngress),
      color: ctx.theme.text,
      marginVertical: 8,
    }}
  >
    {renderInlineNodes(paragraphInline(b), ctx)}
  </Text>
)

const pullquote: Render = (b, ctx, key) => (
  <Text
    key={key}
    style={{
      ...(isChat(ctx) ? spec(ctx).body : roles.paperPullquote),
      fontStyle: 'italic',
      color: ctx.theme.text,
      marginVertical: 14,
      paddingHorizontal: 12,
      textAlign: 'center',
    }}
  >
    {renderInlineNodes(paragraphInline(b), ctx)}
  </Text>
)

// An ordered list's first number: the block's integer `start`, else 1. A JSON
// number only — a string "5" is not a start (compose.ex list_start/1, pdrender
// listStart, @barkpark/react listStart).
export function listStart(b: Record<string, unknown>): number {
  const start = b.start
  return typeof start === 'number' && Number.isInteger(start) ? start : 1
}

const list: Render = (b, ctx, key) => {
  const ordered = b.ordered === true
  const start = listStart(b)
  const items = asList(b.items)
  return (
    <View key={key} style={{ marginVertical: 6, gap: 4 }}>
      {items.map((item, i) => {
        const children = isMap(item)
          ? asList(item.children).filter(
              (child) =>
                isMap(child) &&
                (CAPPED in child ||
                  (typeof child.type === 'string' &&
                    [
                      'list',
                      'bulletList',
                      'bullet_list',
                      'bulleted-list',
                      'bulleted_list',
                      'ordered-list',
                      'numbered_list',
                    ].includes(child.type) &&
                    Array.isArray(child.items))),
            )
          : []
        const body = (
          <Text style={[bodyText(ctx), { flex: 1 }]}>
            {renderInlineNodes(itemInlines(item), ctx)}
          </Text>
        )
        return (
          <View key={i} style={{ flexDirection: 'row', paddingLeft: 8 }}>
            <Text style={[bodyText(ctx), { width: 24 }]}>{ordered ? `${start + i}.` : '•'}</Text>
            {children.length === 0 ? (
              body
            ) : (
              <View style={{ flex: 1 }}>
                {body}
                {children.map((child, j) => {
                  const nested = child as Record<string, unknown>
                  if (CAPPED in nested) return paragraph(child as Block, ctx, j)
                  return list(
                    {
                      ...nested,
                      type: 'list',
                      ordered:
                        nested.ordered === true ||
                        nested.type === 'ordered-list' ||
                        nested.type === 'numbered_list',
                    },
                    ctx,
                    j,
                  )
                })}
              </View>
            )}
          </View>
        )
      })}
    </View>
  )
}

const numberedList: Render = (b, ctx, key) => list({ ...b, ordered: true }, ctx, key)

/* callout */

function calloutTone(theme: Theme, tone: unknown): string {
  switch (str(tone)) {
    case 'success':
      return theme.success
    case 'warning':
      return '#c98a1b'
    case 'danger':
      return theme.danger
    case 'neutral':
      return theme.textMuted
    default:
      return theme.accent // info
  }
}

const callout: Render = (b, ctx, key) => {
  const tone = calloutTone(ctx.theme, b.tone)
  const title = str(b.title)
  // A collapsible callout renders OPEN with its body visible — the same
  // posture as the reference's no-JS degrade (every panel visible pre-
  // hydration); v1 mobile ships no collapse interaction.
  return (
    <View
      key={key}
      style={{
        borderLeftWidth: 3,
        borderLeftColor: tone,
        backgroundColor: ctx.theme.surface,
        borderRadius: 6,
        padding: 12,
        marginVertical: 8,
      }}
    >
      {title !== '' && (
        <Text style={{ ...scale.base, fontWeight: '700', color: ctx.theme.text, marginBottom: 4 }}>
          {title}
        </Text>
      )}
      <Text style={[bodyText(ctx), roles.calloutBody]}>
        {renderInlineNodes(paragraphInline(b), ctx)}
      </Text>
    </View>
  )
}

/* blockquote / quote — content||text body + cite */

const blockquote: Render = (b, ctx, key) => {
  const cite = str(b.cite) || str(b.attribution)
  return (
    <View
      key={key}
      style={{
        borderLeftWidth: 3,
        borderLeftColor: ctx.theme.border,
        paddingLeft: 14,
        marginVertical: 10,
      }}
    >
      <Text style={[bodyText(ctx), { fontStyle: 'italic' }]}>
        {renderInlineNodes(paragraphInline(b), ctx)}
      </Text>
      {cite !== '' && (
        <Text style={{ ...scale.sm, color: ctx.theme.textMuted, marginTop: 4 }}>— {cite}</Text>
      )}
    </View>
  )
}

/* footnote — numbered reference apparatus */

const footnote: Render = (b, ctx, key) => {
  const rows = asList(b.notes)
    .filter(isMap)
    .filter((n) => str(n.text) !== '')
  if (rows.length === 0) return null
  return (
    <View key={key} style={{ marginVertical: 8, gap: 4 }}>
      {rows.map((n, i) => (
        <View key={i} style={{ flexDirection: 'row', gap: 8 }}>
          <Text style={{ ...scale.xs, color: ctx.theme.textMuted, marginTop: 2 }}>{i + 1}.</Text>
          <Text style={{ flex: 1, ...scale.sm, color: ctx.theme.textMuted }}>
            {str(n.text)}
          </Text>
        </View>
      ))}
    </View>
  )
}

export const coreProseRenderers: Record<string, Render> = {
  heading,
  // h-tag spellings → heading at the level the TYPE names (charter D57): 18 live
  // blocks unknown-boxed on every surface until this landed.
  h1: headingAtLevel(1),
  h2: headingAtLevel(2),
  h3: headingAtLevel(3),
  paragraph: paragraphOrNothing,
  eyebrow,
  byline,
  'pre-gate-badge': preGateBadge,
  ingress,
  pullquote,
  list,
  // authoring-drift aliases (the compose.ex / blocks/core.ts choke point)
  bulletList: list,
  bullet_list: list,
  'bulleted-list': list,
  bulleted_list: list,
  numbered_list: numberedList,
  // `ordered-list` is the SAME renderer under a second spelling (charter D57) —
  // 2 live blocks. Sharing numberedList's identity is deliberate: two closures
  // doing the same thing would be duplication, and the alias tripwire below
  // records the shared identity rather than hiding it behind a wrapper.
  'ordered-list': numberedList,
  callout,
  blockquote,
  quote: blockquote,
  footnote,
}
