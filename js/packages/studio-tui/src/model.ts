// The demo fixture and the app state: the Studio's own seed, held in memory, never sent anywhere.
import { type Scheme } from '@barkpark/tui-kit'

// The demo fixture: the Studio's own seed (fixtures/seed.ndjson), held in memory, never sent anywhere.

export const AUTHORS = ['Ada Lovelace', 'Alan Turing', 'Grace Hopper']
export const ORDER = Array.from({ length: 30 }, (_, i) => 30 - i)
export interface Doc {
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
  /** The published version's values, which Discard changes goes back to. */
  live?: Pick<Doc, 'title' | 'slug' | 'excerpt' | 'author' | 'body' | 'featured' | 'rating'>
  changed: boolean // the draft differs from it
}
export function snapshot(d: Doc) {
  const { title, slug, excerpt, author, body, featured, rating } = d
  return { title, slug, excerpt, author, body, featured, rating }
}
/** Discard changes: the draft goes back to the published version (a never-published draft stays). */
export function discard(d: Doc) {
  if (d.live) Object.assign(d, d.live)
  d.changed = !d.published
}
let copies = 0
export function nextCopyId(id: string) {
  copies++
  return `${id}-copy-${copies}`
}
export function seed(): Doc[] {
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
  const docs: Doc[] = [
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
  for (const d of docs) d.live = snapshot(d)
  return docs
}
export const STRUCTURE = [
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
export const SETTINGS = [
  'Site settings ›',
  'Posts by author ›',
  'Editorial ›',
  '...Rest',
  'tag (2)',
  'task (4)',
]
export const DATASETS = ['production', 'studioref']

export type Overlay =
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

export const visible = () =>
  state.type === 0
    ? state.docs.filter((d) => d.title.toLowerCase().includes(state.filter.toLowerCase()))
    : []
export const current = () => state.docs.find((d) => d.id === state.open) ?? null

export function edit(fn: (d: Doc) => void) {
  const d = current()
  if (!d) return
  fn(d)
  d.changed = true
  state.saved = false
  state.savingUntil = state.now + 600 // autosave: "Saving…", then "Saved"
}
export function lastPublished(d: Doc) {
  const min = Math.floor((state.now - (d.publishedAt ?? state.now - 240_000)) / 60_000)
  return min < 1 ? 'Published just now' : `Last published ${min} min. ago`
}
export function toast(t: string) {
  state.toast = { text: t, until: state.now + 2500 }
}
export function publish() {
  const d = current()
  if (!d) return
  if (!d.changed && d.published)
    return toast('Nothing to publish: no changes since the last publish')
  d.published = true
  d.changed = false
  d.publishedAt = state.now
  d.live = snapshot(d)
  toast(`Published “${d.title || 'Untitled'}”`)
  // The button goes quiet once published; the keys stay in the document, on the title.
  state.focusNext = firstFieldFocus()
}
export function newPost() {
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
export function chooseType(i: number) {
  if (i === state.type) return
  state.type = i
  state.filter = ''
  state.cursor = 0
  state.open = null
  state.scroll = 0
}
/** The first Tab stop of the open document's form: the title in Content and All fields, else the groups row. */
export function firstFieldFocus() {
  return state.group === 'meta' ? 'groups/group' : 'title/control'
}
export function openAt(i: number) {
  const d = visible()[i]
  if (!d) return
  state.cursor = i
  state.open = d.id
  state.scroll = 0
  state.focusNext = firstFieldFocus()
}

// ------------------------------------------------------------------------------------------------
