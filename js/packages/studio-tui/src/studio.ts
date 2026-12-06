// Barkpark Studio in a terminal: the structure tool 1:1 with the web Studio, on vercel-labs/tui and
// @barkpark/tui-kit, under the keyboard-and-mouse contract (API.md "Using an app"):
//   Tab / Shift+Tab: panes and fields in reading order. Arrows: inside a pane. Enter: open or act.
//   Esc: close or back one step, never quit. Typing in a list filters it. Ctrl+K: the command palette.
//   ? (F1 in a text field): every key here. q: quit, from the top only. Every control is clickable.
//
//   pnpm --filter @barkpark/studio-tui start   (node src/studio.ts --demo [--scheme light|dark])
import {
  type AppOptions,
  type Frame,
  type Key,
  matchesShortcut,
  type Rect,
  runApp,
  text,
  truncate,
  widthOf,
} from 'tui'
import {
  button,
  buttonSize,
  numberInput,
  palette,
  type Scheme,
  switchControl,
  textarea,
  textField,
  withKit,
} from '@barkpark/tui-kit'
import { fill, K } from '@barkpark/tui-kit/internal'
import { chips, hit, popup, scrollArea, zone } from './blocks.ts'

// ------------------------------------------------------------------------------------------------
// The demo fixture: the Studio's own seed (fixtures/seed.ndjson), held in memory, never sent anywhere.

const AUTHORS = ['Ada Lovelace', 'Alan Turing', 'Grace Hopper']
const ORDER = Array.from({ length: 30 }, (_, i) => 30 - i)
interface Doc {
  id: string
  title: string
  slug: string
  excerpt: string
  author: string
  body: string
  featured: boolean
  rating: number
  published: boolean // a published version exists
  publishedAt?: number // frame time of the last publish
  changed: boolean // the draft differs from it
}
function seed(): Doc[] {
  const history: Doc = {
    id: 'history-fixture',
    title: 'History fixture',
    slug: 'history-fixture',
    excerpt: '',
    author: 'Grace Hopper',
    body: '',
    featured: false,
    rating: 0,
    published: true,
    changed: false,
  }
  return [
    history,
    ...ORDER.map((n) => {
      const nn = String(n).padStart(2, '0')
      return {
        id: `post-${nn}`,
        title: `Fixture post ${nn}`,
        slug: `fixture-post-${nn}`,
        excerpt: `Short excerpt for post ${n}.`,
        author: AUTHORS[n % 3],
        body: `A paragraph of body text for post ${n}.`,
        featured: n % 4 === 0,
        rating: n % 6,
        published: true,
        changed: false,
      }
    }),
  ]
}
const STRUCTURE = [
  'Post',
  'Author',
  'Category',
  'Bulk',
  'Field types',
  'Longform',
  'Note',
  'Paper',
  'Story',
  'Volume',
]
const SETTINGS = [
  'Site settings ›',
  'Posts by author ›',
  'Editorial ›',
  '...Rest',
  'tag (2)',
  'task (4)',
]
const DATASETS = ['production', 'studioref']

type Overlay =
  | null
  | 'palette'
  | 'help'
  | 'dataset'
  | 'actions'
  | 'new'
  | 'confirm-delete'
  | 'confirm-quit'
  | 'author'
  | 'tools'

export const state = {
  scheme: 'light' as Scheme,
  docs: seed(),
  type: 0,
  cursor: 0, // the list's cursor, in the filtered list
  open: 'post-03' as string | null, // the document shown in the document pane
  filter: '',
  group: 'content',
  view: 'edit',
  dataset: 'studioref',
  scroll: 0,
  overlay: null as Overlay,
  ocursor: 0,
  oquery: '',
  returnTo: 'list/list',
  focusNext: 'title/control' as string | null,
  savingUntil: 0,
  saved: false,
  toast: { text: '', until: 0 },
  now: 0,
  quit: () => process.exit(0),
}

export function resetState(over: Partial<typeof state> = {}) {
  Object.assign(
    state,
    {
      docs: seed(),
      type: 0,
      cursor: 0,
      open: 'post-03',
      filter: '',
      group: 'content',
      view: 'edit',
      dataset: 'studioref',
      scroll: 0,
      overlay: null,
      ocursor: 0,
      oquery: '',
      returnTo: 'list/list',
      focusNext: 'title/control',
      savingUntil: 0,
      saved: false,
      toast: { text: '', until: 0 },
    },
    over,
  )
}

const visible = () =>
  state.type === 0
    ? state.docs.filter((d) => d.title.toLowerCase().includes(state.filter.toLowerCase()))
    : []
const current = () => state.docs.find((d) => d.id === state.open) ?? null

function edit(fn: (d: Doc) => void) {
  const d = current()
  if (!d) return
  fn(d)
  d.changed = true
  state.saved = false
  state.savingUntil = state.now + 600 // autosave: "Saving…", then "Saved"
}
function lastPublished(d: Doc) {
  const min = Math.floor((state.now - (d.publishedAt ?? state.now - 240_000)) / 60_000)
  return min < 1 ? 'Published just now' : `Last published ${min} min. ago`
}
function toast(t: string) {
  state.toast = { text: t, until: state.now + 2500 }
}
function publish() {
  const d = current()
  if (!d) return
  if (!d.changed && d.published)
    return toast('Nothing to publish: no changes since the last publish')
  d.published = true
  d.changed = false
  d.publishedAt = state.now
  toast(`Published “${d.title || 'Untitled'}”`)
  // The button goes quiet once published; the keys stay in the document, on the title.
  state.focusNext = firstFieldFocus()
}
function newPost() {
  const n = state.docs.length + 1
  const d: Doc = {
    id: `post-new-${n}`,
    title: '',
    slug: '',
    excerpt: '',
    author: '',
    body: '',
    featured: false,
    rating: 0,
    published: false,
    changed: true,
  }
  state.docs.unshift(d)
  state.type = 0
  state.filter = ''
  state.cursor = 0
  state.open = d.id
  state.group = 'content'
  state.scroll = 0
  state.focusNext = firstFieldFocus()
  toast('New post: give it a title')
}
/** Choosing another type closes the panes to its right, as in the Studio: the open document goes. */
function chooseType(i: number) {
  if (i === state.type) return
  state.type = i
  state.filter = ''
  state.cursor = 0
  state.open = null
  state.scroll = 0
}
/** The first Tab stop of the open document's form: the title in Content and All fields, else the groups row. */
function firstFieldFocus() {
  return state.group === 'meta' ? 'groups/group' : 'title/control'
}
function openAt(i: number) {
  const d = visible()[i]
  if (!d) return
  state.cursor = i
  state.open = d.id
  state.scroll = 0
  state.focusNext = firstFieldFocus()
}

// ------------------------------------------------------------------------------------------------
// Colours: the neutral skin, ink first; data and state keep colour; one rose tongue in the mark.

const TONGUE = '#e5577a'
function C() {
  const p = palette('neutral', state.scheme, 'base')
  return {
    p,
    ground: p.background,
    ink: p.foreground,
    quiet: p.mutedForeground,
    line: p.highlight,
    focusRow: p.highlight, // the focused pane's row: the quiet highlight, words bold
    pathRow: p.muted, // a row on the open path, in a pane without focus
    hover: p.mutedHover,
    chip: p.muted,
    ok: p.successText,
    warn: p.warningText,
  }
}

type St = { fg?: string; bg?: string; bold?: boolean; underline?: boolean }
/** Rows the app's own words may use: the form's viewport while it is drawn, so a field out of view draws nothing. */
let clipRows: { y: number; rows: number } | null = null
function w(frame: Frame, x: number, y: number, s: string, st: St = {}) {
  const c = C()
  if (clipRows && (y < clipRows.y || y >= clipRows.y + clipRows.rows)) return x + widthOf(s)
  text(frame, x, y, s, {
    fg: (st.fg ?? c.ink) as `#${string}`,
    bg: (st.bg ?? c.ground) as `#${string}`,
    bold: st.bold,
    underline: st.underline,
  })
  return x + widthOf(s)
}
const over = (frame: Frame, r: Rect) => {
  const { x, y } = frame.pointer
  return x >= r.x && x < r.x + r.columns && y >= r.y && y < r.y + r.rows
}

/** Which pane has the keys: 0 Content, 1 the list, 2 the document. */
function paneOf(focused: string) {
  if (focused.startsWith('content/')) return 0
  if (focused.startsWith('list/')) return 1
  return 2
}

// ------------------------------------------------------------------------------------------------
// Navbar.

let foldedTools: string[] = []
function navbar(frame: Frame, cols: number) {
  const c = C()
  // The workspace picker: the mark (an ink square with the one rose tongue stitch), the name, ⌄.
  const pr = { x: 0, y: 0, columns: 22, rows: 1 }
  const bg = state.overlay === 'dataset' || over(frame, pr) ? c.hover : c.ground
  fill(pr, bg)
  w(frame, 1, 0, '▐', { fg: c.ink, bg })
  w(frame, 2, 0, 'B', { fg: c.ground, bg: c.ink, bold: true })
  w(frame, 3, 0, '▖', { fg: TONGUE, bg })
  w(frame, 5, 0, 'Barkpark Studio', { bold: true, bg })
  w(frame, 21, 0, '⌄', { fg: c.quiet, bg })
  hit(frame, pr, 'nav-dataset', () => openOverlay('dataset'))
  const plus = { x: 23, y: 0, columns: 3, rows: 1 }
  w(frame, 24, 0, '+', { fg: c.quiet, bg: over(frame, plus) ? c.hover : c.ground })
  hit(frame, plus, 'nav-new', () => openOverlay('new'))
  const find = { x: 27, y: 0, columns: 3, rows: 1 }
  w(frame, 28, 0, '⌕', { fg: c.quiet, bg: over(frame, find) ? c.hover : c.ground })
  hit(frame, find, 'nav-search', () => openOverlay('palette'))
  // The tools, centred; on a narrow screen the last ones go, as the Studio folds them into a menu.
  const all = ['Structure', 'Dashboard', 'Presentation', 'Vision', 'Media', 'Stats', 'Releases']
  const rightW = 22
  let tools = all
  const wOf = (ts: string[]) => ts.reduce((n, t) => n + widthOf(t) + 3, 0)
  while (tools.length > 1 && wOf(tools) + (tools.length < all.length ? 8 : 0) > cols - 36 - rightW)
    tools = tools.slice(0, -1)
  const folded = all.slice(tools.length)
  let tx = Math.max(Math.floor((cols - wOf(tools)) / 2), 33)
  tools.forEach((t, i) => {
    const on = i === 0
    const r = { x: tx, y: 0, columns: widthOf(t) + 2, rows: 1 }
    w(frame, tx, 0, ` ${t} `, {
      bg: on ? c.focusRow : over(frame, r) ? c.hover : c.ground,
      bold: on,
      fg: on ? c.ink : c.quiet,
    })
    hit(frame, r, `tool-${t}`, () => (on ? undefined : toast(`${t} is not in the terminal yet`)))
    tx += r.columns + 1
  })
  if (folded.length) {
    const mr = { x: tx, y: 0, columns: 7, rows: 1 }
    w(frame, tx, 0, ' More ⌄', {
      fg: c.quiet,
      bg: state.overlay === 'tools' || over(frame, mr) ? c.hover : c.ground,
    })
    hit(frame, mr, 'tool-more', () => {
      foldedTools = folded
      openOverlay('tools')
    })
    tx += 8
  }
  // Right: the perspective (Drafts), tasks, presence, help, account.
  if (tx + 2 <= cols - rightW) {
    const persp = { x: cols - rightW, y: 0, columns: 11, rows: 1 }
    w(frame, persp.x, 0, ' ◦ Drafts ⌄ ', { fg: c.ink, bg: over(frame, persp) ? c.hover : c.chip })
    w(frame, persp.x + 1, 0, '◦', { fg: c.warn, bg: over(frame, persp) ? c.hover : c.chip })
    hit(frame, persp, 'nav-perspective', () =>
      toast('Perspective: Drafts (the only one in the demo)'),
    )
    const help = { x: cols - 6, y: 0, columns: 3, rows: 1 }
    w(frame, cols - 9, 0, '✓ ⚇', { fg: c.quiet })
    w(frame, cols - 5, 0, '?', { fg: c.quiet, bg: over(frame, help) ? c.hover : c.ground })
    hit(frame, help, 'nav-help', () => openOverlay('help'))
    w(frame, cols - 2, 0, '◉', { fg: c.quiet })
  }
  w(frame, 0, 1, '─'.repeat(cols), { fg: c.line })
}

// ------------------------------------------------------------------------------------------------
// Panes.

function layout(cols: number, rows: number, pane = 1) {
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
function paneTitle(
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

function contentPane(frame: Frame, r: Rect, focused: boolean) {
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

function listPane(frame: Frame, r: Rect, focused: boolean) {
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
// The document pane.

interface FieldDef {
  id: string // the kit part id; its focus id is `${id}/control`
  h: number
  draw: (frame: Frame, r: Rect, inert: boolean) => void
}

function boxed(frame: Frame, r: Rect, edge: string, rows: string[], o: { dashed?: boolean } = {}) {
  const h = o.dashed ? '╌' : '─'
  const v = o.dashed ? '╎' : '│'
  w(frame, r.x, r.y, `┌${h.repeat(r.columns - 2)}┐`, { fg: edge })
  rows.forEach((_, i) => {
    w(frame, r.x, r.y + 1 + i, v, { fg: edge })
    w(frame, r.x + r.columns - 1, r.y + 1 + i, v, { fg: edge })
  })
  w(frame, r.x, r.y + 1 + rows.length, `└${h.repeat(r.columns - 2)}┘`, { fg: edge })
}

let imageAt = 0
function fieldsFor(d: Doc): FieldDef[] {
  const c = C()
  const content: FieldDef[] = [
    {
      id: 'title',
      h: 4,
      draw: (f, r, inert) =>
        textField(f, r, {
          id: 'title',
          inert,
          label: 'Title',
          placeholder: 'Untitled',
          value: d.title,
          onValueChange: (v) => edit((x) => (x.title = v)),
        }),
    },
    {
      id: 'slug',
      h: 4,
      draw: (f, r, inert) => {
        const gen = { id: 'gen', label: 'Generate', variant: 'secondary' as const }
        const gw = buttonSize(gen).columns
        textField(
          f,
          { ...r, columns: r.columns - gw - 1 },
          {
            id: 'slug',
            inert,
            label: 'Slug',
            value: d.slug,
            onValueChange: (v) => edit((x) => (x.slug = v)),
          },
        )
        button(
          f,
          { x: r.x + r.columns - gw, y: r.y + 1, columns: gw, rows: 3 },
          {
            inert,
            ...gen,
            onPress: () =>
              edit(
                (x) =>
                  (x.slug = x.title
                    .toLowerCase()
                    .replace(/[^a-z0-9]+/g, '-')
                    .replace(/^-|-$/g, '')),
              ),
          },
        )
      },
    },
    {
      id: 'excerpt',
      h: 6,
      draw: (f, r, inert) =>
        textarea(f, r, {
          id: 'excerpt',
          inert,
          label: 'Excerpt',
          lines: 3,
          value: d.excerpt,
          onValueChange: (v) => edit((x) => (x.excerpt = v)),
        }),
    },
    {
      id: 'author',
      h: 4,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Author', { bold: true })
        const b = { x: r.x, y: r.y + 1, columns: r.columns, rows: 3 }
        boxed(f, b, f.focused === 'author/group' ? c.p.ringBorder : c.p.input, [''])
        w(f, r.x + 2, r.y + 2, d.author ? `◉ ${d.author}` : 'Select…', {
          fg: d.author ? c.ink : c.quiet,
        })
        if (d.author) w(f, r.x + 5 + widthOf(d.author), r.y + 2, 'Author', { fg: c.quiet })
        const on = f.focused === 'author/group'
        if (on) w(f, r.x + r.columns - 14, r.y + 2, ' enter: pick ', { bg: c.focusRow, bold: true })
        chips(
          f,
          b,
          {
            id: 'author',
            label: 'Author',
            items: [{ value: 'pick', label: 'pick' }],
            value: 'pick',
            onValueChange: () => openOverlay('author'),
          },
          (chip) => chip(b, 'pick'),
        )
      },
    },
    {
      id: 'categories',
      h: 6,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Categories', { bold: true })
        boxed(f, { x: r.x, y: r.y + 1, columns: r.columns, rows: 4 }, c.line, ['', ''])
        ;['News', 'Guide'].forEach((t, i) => {
          w(f, r.x + 2, r.y + 2 + i, '⠿', { fg: c.quiet })
          w(f, r.x + 4, r.y + 2 + i, t)
          w(f, r.x + r.columns - 4, r.y + 2 + i, '⋯', { fg: c.quiet })
        })
        const add = { x: r.x + 1, y: r.y + 5, columns: 12, rows: 1 }
        const on = f.focused === 'cat-add/group'
        w(f, add.x, add.y, ' + Add item ', {
          bg: on ? c.ink : over(f, add) ? c.hover : c.chip,
          fg: on ? c.ground : c.ink,
          bold: on,
        })
        chips(
          f,
          add,
          {
            id: 'cat-add',
            label: 'Add item',
            items: [{ value: 'add', label: 'add' }],
            value: 'add',
            onValueChange: () => toast('Add item: the category picker comes next'),
          },
          (chip) => chip(add, 'add'),
        )
      },
    },
    {
      id: 'image',
      h: 4,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Main image', { bold: true })
        boxed(f, { x: r.x, y: r.y + 1, columns: r.columns, rows: 3 }, c.p.input, [''], {
          dashed: true,
        })
        w(f, r.x + 2, r.y + 2, '▨  Drag or paste image here', { fg: c.quiet })
        const up = { x: r.x + r.columns - 20, y: r.y + 2, columns: 10, rows: 1 }
        const sel = { x: r.x + r.columns - 9, y: r.y + 2, columns: 8, rows: 1 }
        const on = f.focused === 'image/group'
        const at = imageAt
        w(f, up.x, up.y, ' ⇪ Upload ', {
          bg: on && at === 0 ? c.ink : over(f, up) ? c.hover : c.chip,
          fg: on && at === 0 ? c.ground : c.ink,
        })
        w(f, sel.x, sel.y, ' Select ', {
          bg: on && at === 1 ? c.ink : over(f, sel) ? c.hover : c.chip,
          fg: on && at === 1 ? c.ground : c.ink,
        })
        chips(
          f,
          { x: up.x, y: up.y, columns: 19, rows: 1 },
          {
            id: 'image',
            label: 'Main image',
            items: [
              { value: 'up', label: 'Upload' },
              { value: 'sel', label: 'Select' },
            ],
            value: at === 0 ? 'up' : 'sel',
            onValueChange: (v) => {
              imageAt = v === 'up' ? 0 : 1
            },
          },
          (chip) => (chip(up, 'up'), chip(sel, 'sel')),
        )
        if (on) w(f, r.x + 2, r.y + 2, '▨  enter: open; ←→: choose   ', { fg: c.ink })
      },
    },
    {
      id: 'body',
      h: 7,
      draw: (f, r, inert) => {
        w(f, r.x, r.y, 'Body', { bold: true })
        w(f, r.x + 6, r.y, 'Normal ⌄  B  I  U  ‹›  ⛓  •  1.', { fg: c.quiet })
        textarea(
          f,
          { ...r, y: r.y + 1, rows: r.rows - 1 },
          {
            id: 'body',
            inert,
            lines: 4,
            value: d.body,
            onValueChange: (v) => edit((x) => (x.body = v)),
          },
        )
      },
    },
  ]
  const meta: FieldDef[] = [
    {
      id: 'featured',
      h: 2,
      draw: (f, r, inert) => {
        w(f, r.x, r.y, 'Featured', { bold: true })
        switchControl(
          f,
          { x: r.x, y: r.y + 1, columns: 7, rows: 1 },
          {
            id: 'featured',
            inert,
            checked: d.featured,
            onCheckedChange: (v) => edit((x) => (x.featured = v)),
          },
        )
      },
    },
    {
      id: 'rating',
      h: 4,
      draw: (f, r, inert) =>
        numberInput(
          f,
          { ...r, columns: Math.min(r.columns, 30) },
          {
            id: 'rating',
            inert,
            label: 'Rating',
            value: d.rating,
            min: 0,
            max: 5,
            onValueChange: (v) => edit((x) => (x.rating = v)),
          },
        ),
    },
  ]
  return state.group === 'content' ? content : state.group === 'meta' ? meta : [...content, ...meta]
}

let moreBelow = false
let followed = ''
function documentPane(frame: Frame, r: Rect, focused: boolean) {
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
    clipRows = { y: formTop, rows: height }
    defs.forEach((f, i) => f.draw(frame, { x: fx, y: yOf(tops[i]), columns: fw, rows: f.h }, false))
    clipRows = null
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
// Overlays: command palette, help, dataset picker, document actions, new document, confirms.

interface Entry {
  label: string
  hint?: string
  run: () => void
}

function openOverlay(o: Overlay) {
  if (state.overlay === null) state.returnTo = lastFocus
  state.overlay = o
  state.ocursor = 0
  state.oquery = ''
  if (o === 'dataset') state.ocursor = DATASETS.indexOf(state.dataset)
}
function closeOverlay() {
  state.overlay = null
  state.focusNext = state.returnTo
}
let lastFocus = 'list/list'

function entries(): { title: string; items: Entry[]; query: boolean } {
  const d = current()
  switch (state.overlay) {
    case 'dataset':
      return {
        title: 'Switch dataset (studio-parity)',
        query: false,
        items: DATASETS.map((n) => ({
          label: n,
          hint: n === state.dataset ? 'current' : '',
          run: () => {
            state.dataset = n
            closeOverlay()
            toast(`Switched to ${n}`)
          },
        })),
      }
    case 'tools':
      return {
        title: 'More tools',
        query: false,
        items: foldedTools.map((t) => ({
          label: t,
          run: () => (closeOverlay(), toast(`${t} is not in the terminal yet`)),
        })),
      }
    case 'author':
      return {
        title: 'Author: pick a reference',
        query: false,
        items: AUTHORS.map((a) => ({
          label: a,
          hint: a === d?.author ? 'current' : 'Author',
          run: () => {
            edit((x) => (x.author = a))
            closeOverlay()
          },
        })),
      }
    case 'actions':
      return {
        title: 'Document actions',
        query: false,
        items: [
          { label: 'Publish', hint: 'ctrl+alt+p', run: () => (publish(), closeOverlay()) },
          {
            label: 'Unpublish',
            run: () => {
              if (d) ((d.published = false), (d.changed = true))
              closeOverlay()
              toast('Unpublished: it is a draft again')
            },
          },
          {
            label: 'Discard changes',
            run: () => {
              if (d) d.changed = false
              closeOverlay()
              toast('Changes discarded')
            },
          },
          {
            label: 'Duplicate',
            run: () => {
              if (d)
                state.docs.unshift({
                  ...d,
                  id: `${d.id}-copy`,
                  title: `${d.title} (copy)`,
                  published: false,
                  changed: true,
                })
              closeOverlay()
              toast('Duplicated')
            },
          },
          { label: 'Delete…', hint: 'asks first', run: () => openOverlay('confirm-delete') },
        ],
      }
    case 'confirm-delete':
      return {
        title: `Delete “${d?.title || 'Untitled'}”? This cannot be undone.`,
        query: false,
        items: [
          { label: 'Cancel', run: () => closeOverlay() },
          {
            label: 'Delete',
            run: () => {
              state.docs = state.docs.filter((x) => x.id !== d?.id)
              state.open = null
              state.returnTo = 'list/list'
              closeOverlay()
              toast('Deleted')
            },
          },
        ],
      }
    case 'confirm-quit':
      return {
        title: 'A change is still saving. Quit anyway?',
        query: false,
        items: [
          { label: 'Keep working', run: () => closeOverlay() },
          { label: 'Quit', run: () => state.quit() },
        ],
      }
    case 'new':
      return {
        title: 'Create new document',
        query: false,
        items: [
          { label: 'Post', run: () => (closeOverlay(), newPost()) },
          {
            label: 'Author',
            hint: 'not in the demo',
            run: () => (closeOverlay(), toast('Only Post in the demo')),
          },
        ],
      }
    case 'help':
      return {
        title: `Keys: ${['Content', 'the list', 'the document'][paneOf(state.returnTo)]}`,
        query: false,
        items: helpFor(paneOf(state.returnTo)).map(([k, v]) => ({
          label: `${k.padEnd(14)}${v}`,
          run: () => closeOverlay(),
        })),
      }
    default: {
      const q = state.oquery.toLowerCase()
      const cmds: Entry[] = [
        { label: 'New post', hint: 'ctrl+n', run: () => (closeOverlay(), newPost()) },
        { label: 'Publish', hint: 'ctrl+alt+p', run: () => (closeOverlay(), publish()) },
        { label: 'Document actions…', run: () => openOverlay('actions') },
        { label: 'Switch dataset…', run: () => openOverlay('dataset') },
        {
          label: `Theme: ${state.scheme === 'light' ? 'dark' : 'light'}`,
          run: () => ((state.scheme = state.scheme === 'light' ? 'dark' : 'light'), closeOverlay()),
        },
        { label: 'Keys', hint: '?', run: () => openOverlay('help') },
        { label: 'Quit', hint: 'q', run: () => tryQuit() },
      ]
      const docs: Entry[] = state.docs.map((x) => ({
        label: x.title || 'Untitled',
        hint: 'Post',
        run: () => {
          state.type = 0
          state.filter = ''
          const i = visible().findIndex((v) => v.id === x.id)
          state.overlay = null
          openAt(i)
        },
      }))
      const all = [...cmds, ...docs].filter((e) => !q || e.label.toLowerCase().includes(q))
      return { title: 'Search or run a command', query: true, items: all }
    }
  }
}

function drawOverlay(frame: Frame) {
  if (!state.overlay) return
  const c = C()
  const { title, items, query } = entries()
  const cols = frame.rect.columns
  const bw = Math.min(64, cols - 8)
  const shown = Math.min(items.length, Math.max(3, frame.rect.rows - 14))
  const bh = shown + (query ? 6 : 4)
  const box = { x: Math.floor((cols - bw) / 2), y: 4, columns: bw, rows: bh }
  if (state.ocursor >= items.length) state.ocursor = Math.max(0, items.length - 1)
  popup(
    frame,
    box,
    {
      id: 'popup',
      count: items.length,
      cursor: state.ocursor,
      onMove: (i) => (state.ocursor = i),
      onRun: (i) => items[i]?.run(),
      onClose: () => closeOverlay(),
      query: query ? state.oquery : undefined,
      onQuery: query ? (q) => ((state.oquery = q), (state.ocursor = 0)) : undefined,
    },
    (item) => {
      const bg = c.p.background
      fill(box, bg)
      boxed(frame, box, c.p.input, Array(bh - 2).fill(''))
      // a one-cell shadow
      w(frame, box.x + 1, box.y + bh, ' '.repeat(bw), { bg: c.p.depthM1 })
      w(frame, box.x + 2, box.y + 1, truncate(title, bw - 4), { bold: true })
      let y = box.y + 2
      if (query) {
        w(frame, box.x + 2, y + 1, `⌕ ${state.oquery}▏`, { bold: true })
        if (!state.oquery)
          w(frame, box.x + 5, y + 1, 'Type to search posts and commands', { fg: c.quiet })
        y += 3
      } else y += 1
      const first = Math.max(0, Math.min(state.ocursor - shown + 1, items.length - shown))
      for (let k = 0; k < shown && first + k < items.length; k++) {
        const i = first + k
        const rr = { x: box.x + 1, y: y + k, columns: bw - 2, rows: 1 }
        const on = i === state.ocursor
        const rb = on ? c.focusRow : over(frame, rr) ? c.hover : bg
        fill(rr, rb)
        w(frame, rr.x + 1, rr.y, truncate(items[i].label, bw - 16), { bg: rb, bold: on })
        if (items[i].hint)
          w(
            frame,
            rr.x + rr.columns - widthOf(items[i].hint ?? '') - 1,
            rr.y,
            items[i].hint ?? '',
            { fg: c.quiet, bg: rb },
          )
        item(rr, i)
      }
      if (items.length === 0) w(frame, box.x + 2, y, 'Nothing matches', { fg: c.quiet })
    },
  )
  if (!frame.focused.startsWith('popup/')) frame.focused = 'popup/box'
}

// ------------------------------------------------------------------------------------------------
// Keys for each place: the footer and the help overlay read the same table.

function helpFor(pane: number): [string, string][] {
  const common: [string, string][] = [
    ['tab ⇧tab', 'next / previous pane or field'],
    ['ctrl+k', 'search and commands'],
    ['?', 'keys (f1 in a text field)'],
  ]
  if (pane === 0) return [['↑↓', 'move'], ['enter →', 'open the type'], ...common, ['q', 'quit']]
  if (pane === 1)
    return [
      ['↑↓', 'move'],
      ['enter →', 'open the document'],
      ['type', 'filter the list'],
      ['ctrl+n', 'new post'],
      ['esc ←', 'back to Content'],
      ...common,
    ]
  return [
    ['tab ⇧tab', 'next / previous field'],
    ['←→', 'switch tab or group'],
    ['ctrl+alt+p', 'publish'],
    ['ctrl+k', 'search and commands'],
    ['esc', 'back to the list'],
    ['f1', 'keys'],
  ]
}

/** The footer: the keys that work right here, most important first; what doesn't fit is dropped, never cut. */
function footer(frame: Frame, y: number, cols: number, pane: number) {
  const c = C()
  fill({ x: 0, y, columns: cols, rows: 1 }, c.ground)
  let hints: [string, string][]
  if (state.overlay === 'help') hints = [['esc', 'close']]
  else if (state.overlay)
    hints = [
      ['↑↓', 'move'],
      ['enter', 'choose'],
      ['esc', 'close'],
    ]
  else if (pane === 0)
    hints = [
      ['↑↓', 'move'],
      ['enter', 'open'],
      ['tab', 'next pane'],
      ['ctrl+k', 'search'],
      ['q', 'quit'],
    ]
  else if (pane === 1)
    hints = [
      ['↑↓', 'move'],
      ['enter', 'open'],
      ['type', 'filter'],
      ['ctrl+n', 'new'],
      ['esc', state.filter ? 'clear filter' : 'back'],
      ['ctrl+k', 'search'],
    ]
  else
    hints = [
      ['tab', 'next field'],
      ['ctrl+alt+p', 'publish'],
      ['esc', 'back to list'],
      ['ctrl+k', 'search'],
    ]
  const last: [string, string] = pane === 2 && !state.overlay ? ['f1', 'keys'] : ['?', 'keys']
  const width = (h: [string, string]) => widthOf(h[0]) + 1 + widthOf(h[1]) + 3
  let room = cols - 2 - width(last)
  const kept: [string, string][] = []
  for (const h of hints) {
    if (width(h) > room) break
    kept.push(h)
    room -= width(h)
  }
  let x = 2
  for (const [k, v] of [...kept, last]) {
    x = w(frame, x, y, k, { bold: true })
    x = w(frame, x, y, ` ${v}`, { fg: c.quiet }) + 3
  }
}

// ------------------------------------------------------------------------------------------------

function view(frame: Frame) {
  const { columns, rows } = frame.rect
  const c = C()
  state.now = frame.time
  if (state.now < state.savingUntil || state.now < state.toast.until) frame.animate()
  if (state.focusNext && !state.overlay) {
    frame.focused = state.focusNext
    state.focusNext = null
  }
  if (!frame.focused) frame.focused = 'list/list'
  if (!frame.focused.startsWith('popup/')) lastFocus = frame.focused
  // withKit scopes the neutral skin to everything drawn here, then draws the overlays kit parts open.
  withKit(frame, { skin: 'neutral', scheme: state.scheme, corner: 'soft' }, () => {
    K.partials = []
    K.places.clear()
    K.area = frame.rect
    fill(frame.rect, c.ground)
    const pane = paneOf(state.overlay ? state.returnTo : frame.focused)
    navbar(frame, columns)
    const L = layout(columns, rows, pane)
    if (L.a.columns) {
      contentPane(frame, L.a, pane === 0 && !state.overlay)
      for (let y = L.a.y; y < rows - 1; y++) w(frame, L.a.columns, y, '│', { fg: c.line })
    }
    listPane(frame, L.b, pane === 1 && !state.overlay)
    for (let y = L.b.y; y < rows - 1; y++) w(frame, L.b.x + L.b.columns, y, '│', { fg: c.line })
    if (L.d.columns) documentPane(frame, L.d, pane === 2 && !state.overlay)
    if (state.now < state.toast.until) {
      const t = ` ${state.toast.text} `
      w(frame, columns - widthOf(t) - 2, 2, t, { bg: c.ink, fg: c.ground })
    }
    drawOverlay(frame)
    footer(frame, rows - 1, columns, pane)
    // A focus whose control is gone (a group switch, a publish) goes to the nearest stop in the same
    // pane, never to the first pane on the screen.
    const ids = (frame as unknown as { focusables: { id: string }[] }).focusables.map((f) => f.id)
    if (!state.overlay && !ids.includes(frame.focused)) {
      frame.focused =
        pane === 2 && ids.includes('groups/group')
          ? 'groups/group'
          : pane === 0
            ? 'content/list'
            : 'list/list'
      frame.redraw()
    }
  })
}

function tryQuit() {
  if (state.now < state.savingUntil) openOverlay('confirm-quit')
  else state.quit()
}

function keys(key: Key, frame: Frame) {
  if (key.mouse?.action === 'move') return true // repaint, so hover shows as the pointer moves
  const pane = paneOf(frame.focused)
  if (key.ctrl && key.name === 'char' && key.text === 'c') return (tryQuit(), true)
  if (matchesShortcut(key, 'ctrl+k')) return (openOverlay('palette'), true)
  if (matchesShortcut(key, 'ctrl+alt+p')) return (publish(), true)
  if (key.name === 'f1' || (key.name === 'char' && key.text === '?'))
    return (openOverlay('help'), true)
  if (key.name === 'escape') {
    if (pane === 2) state.focusNext = 'list/list'
    else if (pane === 1 && state.filter) {
      state.filter = ''
      state.cursor = Math.max(
        0,
        visible().findIndex((v) => v.id === state.open),
      )
    } else if (pane === 1) state.focusNext = 'content/list'
    return true // Esc never quits
  }
  if (key.name === 'char' && key.text === 'q' && pane === 0) return (tryQuit(), true)
  if (matchesShortcut(key, 'ctrl+n')) return (newPost(), true)
  return false
}

export const options: AppOptions = { view, keys, mouse: true }

if (import.meta.url === `file://${process.argv[1]}`) {
  const at = process.argv.indexOf('--scheme')
  if (at > 0) state.scheme = process.argv[at + 1] as Scheme
  runApp(options)
}
