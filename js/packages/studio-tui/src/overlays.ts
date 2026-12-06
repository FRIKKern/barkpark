// Overlays (command palette, help, pickers, menus, confirms), the keys table and the footer.
import { type Frame, truncate, widthOf } from 'tui'
import { fill } from '@barkpark/tui-kit/internal'
import { popup } from './blocks.ts'
import { boxed } from './fields.ts'
import { C, over, paneOf, w } from './look.ts'
import {
  AUTHORS,
  DATASETS,
  type Overlay,
  current,
  discard,
  edit,
  newPost,
  nextCopyId,
  openAt,
  publish,
  state,
  toast,
  visible,
} from './model.ts'
import { foldedTools } from './navbar.ts'

// Overlays: command palette, help, dataset picker, document actions, new document, confirms.

export interface Entry {
  label: string
  hint?: string
  run: () => void
}

export function openOverlay(o: Overlay) {
  if (state.overlay === null) state.returnTo = focusMemo.last
  state.overlay = o
  state.ocursor = 0
  state.oquery = ''
  if (o === 'dataset') state.ocursor = DATASETS.indexOf(state.dataset)
}
export function closeOverlay() {
  state.overlay = null
  state.focusNext = state.returnTo
}
export const focusMemo = { last: 'list/list' }

export function entries(): { title: string; items: Entry[]; query: boolean } {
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
              if (d) discard(d)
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
                  id: nextCopyId(d.id),
                  title: `${d.title} (copy)`,
                  published: false,
                  changed: true,
                  live: undefined,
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

export function drawOverlay(frame: Frame) {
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

// Keys for each place: the footer and the help overlay read the same table.

export function helpFor(pane: number): [string, string][] {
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
export function footer(frame: Frame, y: number, cols: number, pane: number) {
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

export function tryQuit() {
  if (state.now < state.savingUntil) openOverlay('confirm-quit')
  else state.quit()
}
