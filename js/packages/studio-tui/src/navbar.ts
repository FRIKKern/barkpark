// The navbar: the workspace picker, + and search, the tools (folding into More), Drafts and help.
import { type Frame, widthOf } from 'tui'
import { fill } from '@barkpark/tui-kit/internal'
import { hit } from './blocks.ts'
import { C, TONGUE, over, w } from './look.ts'
import { state, toast } from './model.ts'
import { openOverlay } from './overlays.ts'

// Navbar.

export let foldedTools: string[] = []
export function navbar(frame: Frame, cols: number) {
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
