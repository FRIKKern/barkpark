// The Content pane and the document list.
import { type Frame, type Rect, truncate, widthOf } from 'tui'
import { fill } from '@barkpark/tui-kit/internal'
import { hit, zone } from './blocks.ts'
import { C, over, w } from './look.ts'
import { SETTINGS, STRUCTURE, chooseType, newPost, openAt, state, toast, visible } from './model.ts'

// Panes.

export function layout(cols: number, rows: number, pane = 1) {
  const top = 2
  const h = rows - top - 1
  if (cols < 110 && pane === 0) {
    // Narrow, with the keys in Content: Content and the list, as the Studio shows the panes left of the focus.
    return {
      a: { x: 0, y: top, columns: 26, rows: h },
      b: { x: 27, y: top, columns: cols - 27, rows: h },
      d: { x: cols, y: top, columns: 0, rows: h },
    }
  }
  const aw = cols >= 180 ? 30 : cols >= 110 ? 23 : 0
  const bw = cols >= 180 ? 42 : cols >= 110 ? 32 : 28
  const bx = aw ? aw + 1 : 0
  return {
    a: { x: 0, y: top, columns: aw, rows: h },
    b: { x: bx, y: top, columns: bw, rows: h },
    d: { x: bx + bw + 1, y: top, columns: cols - bx - bw - 1, rows: h },
  }
}

/** A pane's title: bold ink when the pane has the keys, quiet otherwise. Clicking it gives it the keys. */
export function paneTitle(
  frame: Frame,
  r: Rect,
  title: string,
  focused: boolean,
  id: string,
  focusTo: string,
) {
  const c = C()
  const t = {
    x: r.x + 1,
    y: r.y + 1,
    columns: Math.min(r.columns - 8, widthOf(title) + 2),
    rows: 1,
  }
  w(frame, r.x + 2, r.y + 1, title, { bold: focused, fg: focused ? c.ink : c.quiet })
  hit(frame, t, id, () => (state.focusNext = focusTo))
}

export function contentPane(frame: Frame, r: Rect, focused: boolean) {
  const c = C()
  paneTitle(frame, r, 'Content', focused, 'title-content', 'content/list')
  zone(
    frame,
    { x: r.x, y: r.y + 2, columns: r.columns, rows: r.rows - 2 },
    {
      id: 'content',
      label: 'Content',
      count: STRUCTURE.length,
      cursor: state.type,
      onMove: (i) => chooseType(i),
      onOpen: (i) => {
        chooseType(i)
        state.focusNext = 'list/list'
      },
    },
    (row) => {
      let y = r.y + 3
      STRUCTURE.forEach((t, i) => {
        const on = i === state.type
        const rr = { x: r.x + 1, y, columns: r.columns - 2, rows: 1 }
        const bg = on ? (focused ? c.focusRow : c.pathRow) : over(frame, rr) ? c.hover : c.ground
        fill(rr, bg)
        w(frame, rr.x + 1, y, t, { bg, bold: on && focused })
        w(frame, rr.x + rr.columns - 2, y, '›', { fg: c.quiet, bg })
        row(rr, i)
        y += 2
      })
      w(frame, r.x + 2, y, 'Settings', { fg: c.quiet })
      y += 2
      for (const t of SETTINGS) {
        if (y >= r.y + r.rows - 1) break
        const arrow = t.endsWith(' ›')
        const label = arrow ? t.slice(0, -2) : t
        const rr = { x: r.x + 1, y, columns: r.columns - 2, rows: 1 }
        const hb = over(frame, rr) ? c.hover : c.ground
        fill(rr, hb)
        w(frame, rr.x + 1, y, label, {
          bg: hb,
          fg: t.startsWith('tag') || t.startsWith('task') ? c.quiet : c.ink,
        })
        if (arrow) w(frame, rr.x + rr.columns - 2, y, '›', { fg: c.quiet, bg: hb })
        hit(frame, rr, `set-${label}`, () => toast(`${label} is not in the demo yet`))
        y += 2
      }
    },
  )
}

export function listPane(frame: Frame, r: Rect, focused: boolean) {
  const c = C()
  const docs = visible()
  if (r.x === 0) {
    // Narrow: Content is folded away, so the title leads with "‹ Content", which goes back to it.
    const back = { x: r.x + 1, y: r.y + 1, columns: 11, rows: 1 }
    w(frame, r.x + 2, r.y + 1, '‹ Content', {
      fg: c.quiet,
      bg: over(frame, back) ? c.hover : c.ground,
    })
    hit(frame, back, 'back-content', () => (state.focusNext = 'content/list'))
    paneTitle(
      frame,
      { ...r, x: r.x + 12, columns: r.columns - 12 },
      `/ ${STRUCTURE[state.type]}`,
      focused,
      'title-list',
      'list/list',
    )
  } else paneTitle(frame, r, STRUCTURE[state.type], focused, 'title-list', 'list/list')
  // Header actions: + new, ⋯ sort.
  const plus = { x: r.x + r.columns - 7, y: r.y + 1, columns: 3, rows: 1 }
  w(frame, plus.x + 1, plus.y, '+', { fg: c.quiet, bg: over(frame, plus) ? c.hover : c.ground })
  hit(frame, plus, 'list-new', () =>
    state.type === 0 ? newPost() : toast('Only Post has documents in the demo'),
  )
  // The search row: shows the filter as it is typed; click it to start one.
  const sr = { x: r.x + 1, y: r.y + 3, columns: r.columns - 2, rows: 1 }
  const typing = state.filter !== '' || (focused && state.filter === '' && false)
  fill(sr, over(frame, sr) ? c.hover : c.ground)
  w(frame, sr.x + 1, sr.y, '⌕', { fg: c.quiet, bg: over(frame, sr) ? c.hover : c.ground })
  if (typing)
    w(frame, sr.x + 3, sr.y, `${state.filter}${focused ? '▏' : ''}`, {
      bold: true,
      bg: over(frame, sr) ? c.hover : c.ground,
    })
  else
    w(
      frame,
      sr.x + 3,
      sr.y,
      truncate(focused ? 'Search list (type to filter)' : 'Search list', sr.columns - 4),
      { fg: c.quiet, bg: over(frame, sr) ? c.hover : c.ground },
    )
  hit(frame, sr, 'list-search', () => (state.focusNext = 'list/list'))
  zone(
    frame,
    { x: r.x, y: r.y + 5, columns: r.columns, rows: r.rows - 5 },
    {
      id: 'list',
      label: STRUCTURE[state.type],
      count: docs.length,
      cursor: Math.min(state.cursor, Math.max(0, docs.length - 1)),
      onMove: (i) => (state.cursor = i),
      onOpen: (i) => openAt(i),
      onBack: () => (state.focusNext = 'content/list'),
      filter: state.filter,
      onFilter: (q) => {
        state.filter = q
        state.cursor = 0
      },
    },
    (row) => {
      const top = r.y + 5
      const per = 3
      const fitN = Math.max(1, Math.floor((r.rows - 5) / per))
      const first = Math.max(0, Math.min(state.cursor - fitN + 1, docs.length - fitN))
      if (docs.length === 0) {
        w(
          frame,
          r.x + 2,
          top,
          state.type === 0 ? `No posts match “${state.filter}”` : 'No documents of this type yet',
          { fg: c.quiet },
        )
        w(frame, r.x + 2, top + 1, state.type === 0 ? 'Esc clears the filter' : '+ creates one', {
          fg: c.quiet,
        })
        return
      }
      for (let k = 0; k < fitN && first + k < docs.length; k++) {
        const i = first + k
        const d = docs[i]
        const y = top + k * per
        const on = i === state.cursor
        const shown = d.id === state.open
        const rr = { x: r.x + 1, y, columns: r.columns - 2, rows: 2 }
        const bg =
          on && focused ? c.focusRow : shown ? c.pathRow : over(frame, rr) ? c.hover : c.ground
        fill(rr, bg)
        w(frame, rr.x + 1, y, '▤', { fg: c.quiet, bg })
        w(frame, rr.x + 4, y, truncate(d.title || 'Untitled', rr.columns - 9), {
          bg,
          bold: on && focused,
          fg: d.title ? c.ink : c.quiet,
        })
        w(frame, rr.x + 4, y + 1, truncate(d.author || ' ', rr.columns - 9), { fg: c.quiet, bg })
        w(frame, rr.x + rr.columns - 3, y, '●', {
          fg: d.changed || !d.published ? c.warn : c.ok,
          bg,
        })
        row(rr, i)
      }
    },
  )
}

// ------------------------------------------------------------------------------------------------
