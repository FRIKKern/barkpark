// The document pane: status, Editor/JSON, the field groups, the fields, the publish bar.
import { type Frame, type Rect, truncate, widthOf } from 'tui'
import { button, buttonSize } from '@barkpark/tui-kit'
import { fill, K } from '@barkpark/tui-kit/internal'
import { chips, hit, scrollArea } from './blocks.ts'
import { C, clip, over, w } from './look.ts'
import { current, lastPublished, publish, state, toast } from './model.ts'
import { openOverlay } from './overlays.ts'
import { boxed, fieldsFor } from './fields.ts'

// The document pane.

export let moreBelow = false
export let followed = ''
export function resetDocument() {
  followed = ''
  moreBelow = false
}
export function documentPane(frame: Frame, r: Rect, focused: boolean) {
  const c = C()
  const d = current()
  if (!d) {
    w(frame, r.x + 4, r.y + Math.floor(r.rows / 2), 'Select a document from the list', {
      fg: c.quiet,
    })
    return
  }
  // Header: status pills, then the pane actions (⋯ and close).
  let x = r.x + 2
  for (const [words, dot, on] of [
    ['Published', c.ok, d.published && !d.changed],
    ['Draft', c.warn, d.changed || !d.published],
  ] as const) {
    const bg = on ? c.focusRow : c.chip
    w(frame, x, r.y + 1, ` ● `, { fg: dot, bg })
    x = w(frame, x + 3, r.y + 1, `${words} `, { bg, bold: on, fg: on ? c.ink : c.quiet }) + 1
  }
  // The Studio's header tools, each a click target: share, review, comments, ⋯, split, focus, close.
  if (r.columns >= 60) {
    const tools: [string, string][] = [
      ['⇪', 'Open preview: not in the terminal yet'],
      ['✓', 'Review changes: in the next screen'],
      ['◫', 'Comments: in the next screen'],
    ]
    tools.forEach(([g, msg], i) => {
      const tr = { x: r.x + r.columns - 20 + i * 4, y: r.y + 1, columns: 3, rows: 1 }
      w(frame, tr.x + 1, tr.y, g, { fg: c.quiet, bg: over(frame, tr) ? c.hover : c.ground })
      hit(frame, tr, `doc-tool-${i}`, () => toast(msg))
    })
  }
  const more = { x: r.x + r.columns - 8, y: r.y + 1, columns: 3, rows: 1 }
  const close = { x: r.x + r.columns - 4, y: r.y + 1, columns: 3, rows: 1 }
  w(frame, more.x + 1, more.y, '⋯', { fg: c.quiet, bg: over(frame, more) ? c.hover : c.ground })
  w(frame, close.x + 1, close.y, '✕', { fg: c.quiet, bg: over(frame, close) ? c.hover : c.ground })
  hit(frame, more, 'doc-actions', () => openOverlay('actions'))
  hit(frame, close, 'doc-close', () => {
    state.open = null
    state.focusNext = 'list/list'
  })
  w(frame, r.x + 2, r.y + 3, truncate(d.title || 'Untitled', r.columns - 4), {
    bold: focused,
    fg: d.title ? c.ink : c.quiet,
  })
  // Edit and JSON, then the field groups: both chip groups, Tab stops, ←/→ inside.
  chips(
    frame,
    { x: r.x + 2, y: r.y + 5, columns: 16, rows: 1 },
    {
      id: 'viewtabs',
      label: 'View',
      value: state.view,
      items: [
        { value: 'edit', label: 'Editor' },
        { value: 'json', label: 'JSON' },
      ],
      onValueChange: (v) => (state.view = v),
    },
    (chip) => {
      let vx = r.x + 2
      for (const [v, label] of [
        ['edit', 'Editor'],
        ['json', 'JSON'],
      ] as const) {
        const on = state.view === v
        const cr = { x: vx, y: r.y + 5, columns: widthOf(label) + 2, rows: 1 }
        const f = frame.focused === 'viewtabs/group'
        w(frame, vx, cr.y, ` ${label} `, {
          bg: on && f ? c.ink : on ? c.focusRow : over(frame, cr) ? c.hover : c.ground,
          bold: on,
          fg: on && f ? c.ground : on ? c.ink : c.quiet,
        })
        chip(cr, v)
        vx += cr.columns + 1
      }
    },
  )
  const fw = Math.min(64, r.columns - (r.columns >= 60 ? 12 : 4))
  const fx = r.x + Math.floor((r.columns - fw) / 2)
  const formTop = r.y + 7
  const formBottom = r.y + r.rows - 4
  if (state.view === 'json') {
    const json = JSON.stringify(
      {
        _id: d.id,
        _type: 'post',
        title: d.title,
        slug: { current: d.slug },
        excerpt: d.excerpt,
        featured: d.featured,
        rating: d.rating,
      },
      null,
      2,
    ).split('\n')
    json
      .slice(0, formBottom - formTop)
      .forEach((l, i) => w(frame, fx, formTop + i, l, { fg: c.quiet }))
  } else {
    // The groups row is part of the form: it scrolls with it.
    const defs = fieldsFor(d)
    const tops: number[] = []
    let vy = 9 // after "Post", the title, two blank lines, "Used on 2 pages", the groups row and gaps
    for (const f of defs) {
      tops.push(vy)
      vy += f.h + 1
    }
    const height = formBottom - formTop
    // Keep the focused field in view, when the focus moves; the wheel may scroll away from it after.
    const owns: Record<string, string[]> = {
      slug: ['gen/'],
      author: ['author/'],
      categories: ['cat-add/'],
      image: ['image/'],
    }
    const fi = defs.findIndex(
      (f) =>
        frame.focused.startsWith(`${f.id}/`) ||
        (owns[f.id] ?? []).some((p) => frame.focused.startsWith(p)),
    )
    const moved = frame.focused !== followed
    followed = frame.focused
    if (fi >= 0 && moved) {
      if (tops[fi] - state.scroll < 0) state.scroll = tops[fi]
      if (tops[fi] + defs[fi].h - state.scroll > height)
        state.scroll = tops[fi] + defs[fi].h - height
    }
    state.scroll = Math.max(0, Math.min(state.scroll, Math.max(0, vy - height)))
    const yOf = (v: number) => formTop + v - state.scroll
    const inView = (v: number, h: number) => yOf(v) >= formTop && yOf(v) + h <= formBottom
    if (inView(0, 2)) {
      w(frame, fx, yOf(0), 'Post', { fg: c.quiet })
      w(frame, fx, yOf(1), truncate(d.title || 'Untitled', fw), {
        bold: true,
        fg: d.title ? c.ink : c.quiet,
      })
    }
    const groups = [
      ['all', 'All fields ⓘ'],
      ['content', 'Content'],
      ['meta', 'Meta ⓘ'],
    ] as const
    if (inView(4, 3)) {
      const used = { x: fx, y: yOf(4), columns: fw, rows: 3 }
      boxed(frame, used, c.line, [''])
      w(frame, fx + 2, yOf(5), '›  Used on 2 pages', { bg: over(frame, used) ? c.hover : c.ground })
      hit(frame, used, 'used-on', () =>
        toast('Used on: Home, Blog (the pages that show this post)'),
      )
    }
    chips(
      frame,
      { x: fx, y: Math.max(formTop, yOf(7)), columns: fw, rows: 1 },
      {
        id: 'groups',
        label: 'Field groups',
        value: state.group,
        items: groups.map(([value, label]) => ({ value, label })),
        onValueChange: (v) => {
          state.group = v
          state.scroll = 0
        },
      },
      (chip) => {
        if (!inView(7, 1)) return
        let gx = fx
        const gy = yOf(7)
        for (const [v, label] of groups) {
          const on = state.group === v
          const cr = { x: gx, y: gy, columns: widthOf(label) + 2, rows: 1 }
          const f = frame.focused === 'groups/group'
          w(frame, gx, gy, ` ${label} `, {
            bg: on && f ? c.ink : on ? c.focusRow : over(frame, cr) ? c.hover : c.ground,
            bold: on,
            fg: on && f ? c.ground : on ? c.ink : c.quiet,
          })
          chip(cr, v)
          gx += cr.columns + 2
        }
      },
    )
    K.clip = { x: r.x, y: formTop, columns: r.columns, rows: height }
    // Every field is drawn, clipped to the viewport: one out of view draws nothing but is still a
    // Tab stop, and the scroll follows the focus, so Tab walks the whole form.
    clip.rows = { y: formTop, rows: height }
    defs.forEach((f, i) => f.draw(frame, { x: fx, y: yOf(tops[i]), columns: fw, rows: f.h }, false))
    clip.rows = null
    K.clip = frame.rect
    if (state.scroll + height < vy) moreBelow = true
    // The wheel scrolls the form, drawn last so it is asked first: over a field it scrolls the page
    // (as the Studio's page does), and a click falls through to the field below.
    scrollArea(
      frame,
      { x: r.x, y: formTop, columns: r.columns, rows: height },
      'form-scroll',
      (dlt) => (state.scroll = Math.max(0, state.scroll + dlt)),
    )
  }
  // The publish bar: status (Saving… / Saved / last published), Publish, the menu.
  const fy = r.y + r.rows - 3
  w(frame, r.x + 1, fy - 1, '─'.repeat(r.columns - 2), { fg: c.line })
  if (moreBelow)
    w(frame, r.x + r.columns - 29, fy - 1, ' ↓ more below (wheel, Tab) ', { fg: c.quiet })
  moreBelow = false
  const saving = state.now < state.savingUntil
  const status = saving
    ? 'Saving…'
    : d.changed
      ? 'Saved · not published'
      : d.published
        ? lastPublished(d)
        : 'Draft'
  w(frame, r.x + 2, fy + 1, status, { fg: c.quiet })
  const canPublish = d.changed || !d.published
  const pub = { id: 'publish', label: 'Publish', variant: 'primary' as const, icon: '⇪' }
  const pw = buttonSize(pub).columns
  if (canPublish)
    button(
      frame,
      { x: r.x + r.columns - pw - 6, y: fy, columns: pw, rows: 3 },
      { ...pub, onPress: publish },
    )
  else {
    // Nothing to publish: the Studio's greyed button, a quiet chip with muted words.
    const pr = { x: r.x + r.columns - pw - 6, y: fy + 1, columns: pw, rows: 1 }
    fill(pr, c.chip)
    w(frame, pr.x + Math.floor((pw - 9) / 2), pr.y, '⇪ Publish', { fg: c.quiet, bg: c.chip })
    hit(frame, pr, 'publish-idle', () => publish())
  }
  const pm = { x: r.x + r.columns - 5, y: fy + 1, columns: 3, rows: 1 }
  w(frame, pm.x + 1, pm.y, '⋯', { fg: c.quiet, bg: over(frame, pm) ? c.hover : c.ground })
  hit(frame, pm, 'doc-actions-2', () => openOverlay('actions'))
}

// ------------------------------------------------------------------------------------------------
