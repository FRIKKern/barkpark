// The one diff rendering: the chat `chat-tool-diff` card (chat.tsx) and the
// paper `diff` block (blocks/core-code.tsx) both draw through renderDiff. Each
// caller produces its own rows; everything on screen is decided here.
import type { ReactNode } from 'react'
import { ScrollView, Text, View } from 'react-native'

import type { Theme } from '../../ui/theme'
import { roles, scale } from '../../ui/typography'
import { MONO } from './register'

/**
 * Lines drawn before a diff folds behind an honest overflow footnote. THE
 * SHARED CONSTANT: components.ex `@chat_diff_budget 20`,
 * chat_tool_renderer.ex `@collapsed_budget`, chat_blocks.go `chatDiffBudget`,
 * chat.ts `CHAT_DIFF_BUDGET`. Mobile is the fifth hand-synced copy — the
 * golden fixture test is the drift tripwire.
 */
export const CHAT_DIFF_BUDGET = 20

export interface DiffLine {
  /** '+' | '-' | 'gap' (a hunk separator) | 'file' (see `fileHeadings`).
   * Anything else, '@' hunk headers included, draws as a context line. */
  op: string
  text: string
}

function countOp(lines: DiffLine[], op: string): number {
  return lines.filter((l) => l.op === op).length
}

/** Drawable (non-gap) lines — the denominator the budget folds against
 * (chat_blocks.go diffOverflow). A `gap` is a hunk separator rule, not a line
 * of code, so it never spends budget. */
export function drawableCount(lines: DiffLine[]): number {
  return lines.filter((l) => l.op !== 'gap').length
}

function diffLineStyle(op: string, theme: Theme): { prefix: string; color: string; bg?: string } {
  switch (op) {
    case '+':
      return { prefix: '+ ', color: theme.success, bg: theme.successSoft }
    case '-':
      return { prefix: '- ', color: theme.danger, bg: theme.dangerSoft }
    default:
      // An unknown op degrades to the context rendering rather than vanishing.
      return { prefix: '  ', color: theme.textMuted }
  }
}

interface DiffOptions {
  lines: DiffLine[]
  /** Shown bold in the header; '' draws none. */
  path: string
  /** Shown dim after the path; '' draws none. */
  lang?: string
  /** The header tally. Counted from `lines` when absent. */
  added?: number
  removed?: number
  /** Draw a 'file' line as a bold path heading instead of a context line. */
  fileHeadings?: boolean
  marginVertical: number
}

/** A function, not a component: block renderers return plain element trees
 * that can be walked without a native host. */
export function renderDiff(
  {
    lines,
    path,
    lang = '',
    added = countOp(lines, '+'),
    removed = countOp(lines, '-'),
    fileHeadings = false,
    marginVertical,
  }: DiffOptions,
  theme: Theme,
  key: string | number,
): ReactNode {
  // The budget is DRAWABLE-ONLY on every surface (charter D40): a gap hunk
  // separator never spends budget, and never draws once the budget is spent —
  // a rule introducing rows the fold already discarded would be chrome for
  // nothing (the terminal twin skips it the same way).
  const rows: ReactNode[] = []
  let shown = 0
  lines.forEach((ln, i) => {
    if (shown >= CHAT_DIFF_BUDGET) return
    if (ln.op === 'gap') {
      rows.push(
        <View
          key={`g${i}`}
          style={{ height: 1, backgroundColor: theme.border, marginVertical: 4, minWidth: 120 }}
        />,
      )
      return
    }
    shown++
    if (fileHeadings && ln.op === 'file') {
      rows.push(
        <Text
          key={i}
          style={{
            ...roles.chatApparatus,
            fontFamily: MONO,
            fontWeight: '700',
            color: theme.text,
            marginTop: 4,
          }}
        >
          {ln.text}
        </Text>,
      )
      return
    }
    const s = diffLineStyle(ln.op, theme)
    rows.push(
      <Text
        key={i}
        style={{
          ...roles.chatApparatus,
          fontFamily: MONO,
          color: s.color,
          backgroundColor: s.bg,
        }}
      >
        {s.prefix + ln.text}
      </Text>,
    )
  })

  const overflow = drawableCount(lines) - CHAT_DIFF_BUDGET

  return (
    <View
      key={key}
      style={{
        backgroundColor: theme.codeBg,
        borderRadius: 8,
        paddingHorizontal: 10,
        paddingVertical: 8,
        marginVertical,
      }}
    >
      <View style={{ flexDirection: 'row', alignItems: 'baseline', gap: 8, marginBottom: 4 }}>
        {path !== '' && (
          <Text
            numberOfLines={1}
            style={{ ...scale.xs, flexShrink: 1, fontFamily: MONO, fontWeight: '700', color: theme.text }}
          >
            {path}
          </Text>
        )}
        {lang !== '' && <Text style={{ ...scale.xs, color: theme.textMuted }}>{lang}</Text>}
        <Text style={{ ...scale.xs, fontFamily: MONO, color: theme.success }}>
          {'+' + added}
          <Text style={{ color: theme.textMuted }}>{' '}</Text>
          <Text style={{ color: theme.danger }}>{'−' + removed}</Text>
        </Text>
      </View>
      {/* A diff must never re-wrap — that breaks column alignment — so the body
          scrolls sideways: ONE scroller for this row. */}
      <ScrollView horizontal showsHorizontalScrollIndicator={false}>
        <View>{rows}</View>
      </ScrollView>
      {overflow > 0 && (
        <Text style={{ ...scale.micro, fontFamily: MONO, color: theme.textMuted, marginTop: 2 }}>
          {`… +${overflow} more ${overflow === 1 ? 'line' : 'lines'}`}
        </Text>
      )}
    </View>
  )
}
