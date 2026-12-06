// Barkpark Studio in a terminal: the structure tool 1:1 with the web Studio, on vercel-labs/tui and
// @barkpark/tui-kit, under the keyboard-and-mouse contract (API.md "Using an app"):
//   Tab / Shift+Tab: panes and fields in reading order. Arrows: inside a pane. Enter: open or act.
//   Esc: close or back one step, never quit. Typing in a list filters it. Ctrl+K: the command palette.
//   ? (F1 in a text field): every key here. q: quit, from the top only. Every control is clickable.
//
//   pnpm --filter @barkpark/studio-tui start   (node src/studio.ts --demo [--scheme light|dark])
import { type AppOptions, type Frame, type Key, matchesShortcut, runApp, widthOf } from 'tui'
import { type Scheme, withKit } from '@barkpark/tui-kit'
import { fill, K } from '@barkpark/tui-kit/internal'
import { documentPane, resetDocument } from './document.ts'
import { resetFields } from './fields.ts'
import { C, clip, paneOf, w } from './look.ts'
import { newPost, publish, resetState, state, visible } from './model.ts'
import { navbar } from './navbar.ts'
import { drawOverlay, focusMemo, footer, openOverlay, tryQuit } from './overlays.ts'
import { contentPane, layout, listPane } from './panes.ts'

export { resetState, state } from './model.ts'

/** Everything the app keeps between frames, back to its start: the state and each module's own. */
export function resetApp(over: Parameters<typeof resetState>[0] = {}) {
  resetState(over)
  resetDocument()
  resetFields()
  clip.rows = null
  focusMemo.last = 'list/list'
}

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
  if (!frame.focused.startsWith('popup/')) focusMemo.last = frame.focused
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
  // withKit restores K when it returns, but a kit part edits on a key (tfEdit) through K.frame, between
  // frames. Until the kit keeps the frame for its key handlers, the app leaves it set.
  K.frame = frame
  K.p = C().p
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
