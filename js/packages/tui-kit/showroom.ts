// The BarkUI showroom in a terminal: the web showroom (build/showroom.mjs) laid out in cells. The
// left list of parts; a top bar with the same five switches, Skin, Scheme, Surface, Width and Corner;
// each part's name, family and element, its summary, what it does not cover, its proof lights, and its
// stage of states, row for row as its example.html. Every key the page takes is on the footer.
//
//   node showroom.ts [--part button] [--skin fjord] [--scheme dark] [--surface raised] [--width phone] [--corner stitch]
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import {
  type AppOptions,
  definePrimitive,
  type Frame,
  type Key,
  type Rect,
  runApp,
  text,
  truncate,
  widthOf,
  wrap,
} from 'tui'
import { isEnter, typed } from './src/common.ts'
import {
  CORNERS,
  type Corner,
  K,
  pageColours,
  palette,
  SKINS_LIST,
  type Scheme,
  SURFACES,
  type Surface,
} from './src/internal.ts'
import { PARTS, UI_SDK } from './src/data/parts.ts'
import { layRows, stageWidth } from './showroom/layout.ts'
import { PAGES, resetStore } from './showroom/pages.ts'

const root = import.meta.dirname

// ------------------------------------------------------------------------------------------------
// The view: the five switches, as controls.mjs keeps them in the hash.

export interface View {
  skin: string
  scheme: 'light' | 'dark' | 'system'
  surface: Surface
  width: 'desktop' | 'phone'
  corner: Corner
}

const SWITCHES = [
  { key: 'skin', label: 'Skin', values: SKINS_LIST },
  { key: 'scheme', label: 'Scheme', values: ['light', 'dark', 'system'] },
  { key: 'surface', label: 'Surface', values: [...SURFACES] },
  { key: 'width', label: 'Width', values: ['desktop', 'phone'] },
  { key: 'corner', label: 'Corner', values: [...CORNERS] },
] as const

export const state = {
  view: {
    skin: 'neutral',
    scheme: 'system',
    surface: 'base',
    width: 'desktop',
    corner: 'soft',
  } as View,
  part: 0,
  scroll: 0,
  quit: false,
}

/** What "system" is in a terminal: the terminal's own background, when it says (COLORFGBG), else dark. */
export function systemScheme(): Scheme {
  const bg = (process.env.COLORFGBG ?? '').split(';').pop()
  if (bg !== undefined && bg !== '' && !Number.isNaN(Number(bg)))
    return Number(bg) >= 7 && Number(bg) !== 8 ? 'light' : 'dark'
  return 'dark'
}

export function scheme(): Scheme {
  return state.view.scheme === 'system' ? systemScheme() : state.view.scheme
}

export function reset(view: Partial<View> = {}, part = 'button') {
  state.view = {
    skin: 'neutral',
    scheme: 'light',
    surface: 'base',
    width: 'desktop',
    corner: 'soft',
    ...view,
  }
  state.part = Math.max(
    0,
    PARTS.findIndex((p) => p.name === part),
  )
  state.scroll = 0
  resetStore()
  // A press's flash is timed on its app's clock; a new app's clock starts at 0, so a flash left from
  // the last one would draw a control pressed that nobody pressed.
  K.flashes.clear()
}

function cycle(index: number) {
  const sw = SWITCHES[index]
  const values = sw.values as readonly string[]
  const now = (state.view as unknown as Record<string, string>)[sw.key]
  ;(state.view as unknown as Record<string, string>)[sw.key] =
    values[(values.indexOf(now) + 1) % values.length]
}

function choosePart(index: number) {
  state.part = (index + PARTS.length) % PARTS.length
  state.scroll = 0
}

// ------------------------------------------------------------------------------------------------
// Proof lights: on only for what this repo's check proved, read from proof.json (written by check.ts).

interface Proof {
  ranAt: string
  parts: Record<string, Record<string, { pass: boolean; detail?: string }>>
}
const LIGHTS: [string, string][] = [
  ['keys', 'Pressed by real keys'],
  ['skins', '6 skins'],
  ['schemes', 'Light and dark'],
  ['sizes', '80, 120 and 200 columns'],
  ['contrast', 'Rings and words at contrast'],
]
function readProof(): Proof | null {
  const file = join(root, 'proof.json')
  if (!existsSync(file)) return null
  try {
    return JSON.parse(readFileSync(file, 'utf8')) as Proof
  } catch {
    return null
  }
}
const proof = readProof()

// ------------------------------------------------------------------------------------------------
// The list of parts: one Tab stop, Up and Down choose a part (as the web's links scroll to one),
// typing a letter jumps to the part it starts, Enter goes to the part's first control.

const Nav = definePrimitive({
  name: 'nav',
  state: () => ({ typed: '', at: 0 }),
  api: () => ({}),
  slots: (slot, Root) => {
    const List = slot('list', {
      focusable: true,
      keys: (key, part) => {
        if (key.name === 'down') return (choosePart(state.part + 1), true)
        if (key.name === 'up') return (choosePart(state.part - 1), true)
        if (key.name === 'home') return (choosePart(0), true)
        if (key.name === 'end') return (choosePart(PARTS.length - 1), true)
        // A letter jumps to the part it starts, except q, which no part starts with: it quits, as the footer says.
        if (typed(key) && /[a-z]/i.test(key.text) && !key.shift && key.text !== 'q') {
          const now = part.frame.time
          part.state.typed = now - part.state.at > 600 ? key.text : part.state.typed + key.text
          part.state.at = now
          const from = part.state.typed.length === 1 ? state.part + 1 : state.part
          for (let i = 0; i < PARTS.length; i++) {
            const at = (from + i) % PARTS.length
            if (PARTS[at].name.startsWith(part.state.typed.toLowerCase()))
              return (choosePart(at), true)
          }
          return true
        }
        return false
      },
      draw: (part) => {
        const c = colours()
        const { x, y, columns, rows } = part.rect
        const first = Math.max(0, Math.min(state.part - rows + 1, PARTS.length - rows))
        for (let i = 0; i < rows && first + i < PARTS.length; i++) {
          const at = first + i
          const chosen = at === state.part
          // The chosen part: ink and weight; with the list's focus, the quiet highlight fill too (never an edge bar).
          const bg = chosen && part.focused ? c.highlight : c.ground
          const fg = chosen ? c.ink : c.quiet
          text(
            part.frame,
            x,
            y + i,
            ` ${truncate(PARTS[at].name, columns - 2)}`.padEnd(columns),
            { fg, bg, bold: chosen },
            part.rect,
          )
        }
      },
    })
    return { Root, List }
  },
})

function colours() {
  const s = scheme()
  const page = pageColours(s)
  const p = palette(state.view.skin, s, 'base')
  return { ...page, highlight: p.highlight, focus: p.ringBorder }
}

// ------------------------------------------------------------------------------------------------
// Drawing.

function drawTop(frame: Frame, columns: number) {
  const c = colours()
  const sdk = `${PARTS.length} parts on UI SDK ${UI_SDK}, drawn in cells with tui 0.2.1.`
  const lit = proof
    ? `Proof lights from the check run at ${proof.ranAt.replace('T', ' ').slice(0, 16)} UTC.`
    : 'No check run yet, so every proof light is off.'
  text(frame, 2, 0, 'BarkUI', { fg: c.ink, bold: true, bg: c.ground })
  text(frame, 10, 0, truncate(`${sdk} ${lit}`, Math.max(0, columns - 12)), {
    fg: c.quiet,
    bg: c.ground,
  })
  // The switches, as the web's radio groups: the legend quiet, the chosen value ink and underlined.
  // Where every value does not fit in two rows, each switch shows its chosen value alone.
  const groups = SWITCHES.map((sw, i) => {
    const values = sw.values as readonly string[]
    const now = (state.view as unknown as Record<string, string>)[sw.key]
    return {
      sw,
      i,
      values,
      now,
      width:
        widthOf(`${i + 1} ${sw.label}  `) +
        values.reduce((n, v) => n + widthOf(v) + 2, 0) +
        (now === 'system' ? 7 : 0) +
        2,
    }
  })
  let lines = 1
  let run = 2
  for (const g of groups) {
    if (run > 2 && run + g.width > columns) {
      lines++
      run = 2
    }
    run += g.width
  }
  const compact = lines > 2
  let x = 2
  let y = 1
  for (const g of groups) {
    const label = (v: string) =>
      v === 'system' && g.now === 'system' ? `system (${systemScheme()})` : v
    const width = compact ? widthOf(`${g.i + 1} ${g.sw.label} ${label(g.now)}`) + 2 : g.width
    if (x > 2 && x + width > columns) {
      x = 2
      y++
    }
    x = text(frame, x, y, `${g.i + 1}`, { fg: c.ink, bg: c.line, bold: true })
    x = text(frame, x, y, ` ${g.sw.label}${compact ? ' ' : '  '}`, { fg: c.quiet, bg: c.ground })
    for (const v of compact ? [g.now] : g.values) {
      const on = v === g.now
      x = text(
        frame,
        x,
        y,
        label(v),
        on ? { fg: c.ink, bg: c.ground, underline: true } : { fg: c.quiet, bg: c.ground },
      )
      if (!compact) x = text(frame, x, y, '  ', { bg: c.ground })
    }
    x += 2
  }
  return y + 1
}

function hairline(frame: Frame, x: number, y: number, columns: number) {
  const c = colours()
  text(frame, x, y, '─'.repeat(Math.max(0, columns)), { fg: c.line, bg: c.ground })
}

/** The footer: every key the page takes, always shown; what changes with the focus says so. */
function footer(frame: Frame, y: number, columns: number) {
  const c = colours()
  const typing = K.typing
  const navFocused = frame.focused === 'nav/list'
  // An open list, dialog, popover or tooltip takes Escape first: the footer says so.
  const overlay = K.layers.length > 0
  const parts: [string, string][] = typing
    ? [
        ['esc', overlay ? 'close the list' : 'leave the box'],
        ['tab', 'next'],
        ['shift+tab', 'back'],
        ['1-5', 'switches, once out of the box'],
        ['ctrl+c', 'quit'],
      ]
    : [
        ['tab', 'next'],
        ['shift+tab', 'back'],
        [navFocused ? '↑↓' : '[ ]', navFocused ? 'parts' : 'part'],
        ['enter', navFocused ? 'into the stage' : 'press'],
        ['1-5', 'switches'],
        ['pgup/pgdn', 'scroll'],
        ['esc', overlay ? 'close' : 'parts list'],
        ['q', 'quit'],
      ]
  const SHORT: Record<string, string> = {
    next: 'next',
    back: 'back',
    'into the stage': 'in',
    press: 'press',
    switches: 'view',
    scroll: 'scroll',
    'parts list': 'list',
    quit: 'quit',
    parts: 'parts',
    part: 'part',
    'leave the box': 'leave box',
    'switches, once out of the box': 'view, out of box',
    'close the list': 'close',
    close: 'close',
  }
  const full = parts.reduce((n, [k, w]) => n + widthOf(`${k} ${w}`) + 3, 2)
  const narrow = full > columns
  const merged = narrow
    ? [
        ['tab/⇧tab', 'move'] as [string, string],
        ...parts.filter(([k]) => k !== 'tab' && k !== 'shift+tab'),
      ]
    : parts
  const shown = narrow
    ? merged.map(([k, w]) => [k.replace('pgup/pgdn', 'pgup/dn'), SHORT[w] ?? w] as [string, string])
    : parts
  const sep = narrow ? '  ' : ' · '
  let x = 2
  shown.forEach(([k, words], i) => {
    const w = widthOf(`${k} ${words}`)
    if (x < 0 || x + w > columns) return void (x = -1)
    if (i > 0) x = text(frame, x, y, sep, { fg: c.line, bg: c.ground })
    if (x + w > columns) return void (x = -1)
    x = text(frame, x, y, k, { fg: c.ink, bg: c.ground, bold: true })
    x = text(frame, x, y, ` ${words}`, { fg: c.quiet, bg: c.ground })
  })
}

interface Line {
  text: string
  style: 'name' | 'meta' | 'body' | 'strong' | 'note' | 'lights' | 'blank'
  indent?: number
  /** A span drawn as the web's <code>: from this column, this many cells. */
  code?: [number, number]
  /** For a lights line: which lights it holds. */
  lights?: { words: string; on: boolean }[]
}

function headLines(name: string, width: number): Line[] {
  const info = PARTS.find((p) => p.name === name)
  if (!info) return []
  const wide = width
  const w = Math.min(width, 76)
  const lines: Line[] = [
    { text: name, style: 'name' },
    {
      text: `${info.family} · <${info.element}>`,
      style: 'meta',
      code: [info.family.length + 3, info.element.length + 2],
    },
    { text: '', style: 'blank' },
  ]
  for (const l of wrap(info.summary, w)) lines.push({ text: l, style: 'body' })
  if (info.notCovered.length) {
    lines.push({ text: '', style: 'blank' }, { text: 'Not covered', style: 'strong' })
    for (const n of info.notCovered) {
      const wrapped = wrap(`${n.name}: ${n.why}`, w - 2)
      wrapped.forEach((l, i) =>
        lines.push({
          text: `${i === 0 ? '• ' : '  '}${l}`,
          style: 'note',
          code: i === 0 ? [2, Math.min(n.name.length, l.length)] : undefined,
        }),
      )
    }
  }
  lines.push({ text: '', style: 'blank' })
  // The proof lights, wrapped as the web's flex row wraps them.
  const run = proof?.parts?.[name]
  let current: { words: string; on: boolean }[] = []
  let used = 0
  for (const [key, label] of LIGHTS) {
    const light = run?.[key]
    const on = light?.pass === true
    const words = `${on ? '●' : '○'} ${label}${on ? '' : light ? ' (failed)' : ' (not run yet)'}`
    if (current.length && used + widthOf(words) > wide) {
      lines.push({ text: '', style: 'lights', lights: current })
      current = []
      used = 0
    }
    current.push({ words, on })
    used += widthOf(words) + 3
  }
  // The surfaces the run proved them on: every one, since the check draws each part on all four.
  const said = { words: proof ? 'proved on every surface' : '', on: false }
  if (current.length && used + widthOf(said.words) > wide) {
    lines.push({ text: '', style: 'lights', lights: current })
    current = []
  }
  if (said.words) current.push(said)
  if (current.length) lines.push({ text: '', style: 'lights', lights: current })
  return lines
}

function drawLights(frame: Frame, x: number, y: number, line: Line, clip: Rect) {
  const c = colours()
  let at = x
  for (const l of line.lights ?? [])
    at = text(frame, at, y, l.words, { fg: l.on ? c.ink : c.quiet, bg: c.ground }, clip) + 3
}

const NAV_WIDTH = 19

function view(frame: Frame) {
  const { columns, rows } = frame.rect
  const c = colours()
  const s = scheme()
  K.frame = frame
  K.typing = false
  K.partials = []
  K.layers = []
  K.places.clear()
  K.corner = state.view.corner
  K.phone = state.view.width === 'phone'
  K.pointer = frame.pointer
  text(frame, 0, 0, '', {})
  for (let y = 0; y < rows; y++) text(frame, 0, y, ' '.repeat(columns), { bg: c.ground })

  const topRows = drawTop(frame, columns)
  hairline(frame, 0, topRows, columns)
  const bodyTop = topRows + 1
  const footY = rows - 1
  const bodyRows = Math.max(1, footY - bodyTop)
  const navW = Math.min(NAV_WIDTH, Math.max(12, Math.floor(columns / 5)))
  Nav.Root(frame, { id: 'nav', label: 'Parts' }, (root) =>
    Nav.List(root, { x: 1, y: bodyTop + 1, columns: navW - 2, rows: bodyRows - 1 }),
  )
  for (let y = bodyTop; y < footY; y++) text(frame, navW, y, '│', { fg: c.line, bg: c.ground })

  // The main column: the part's head, then its stage, scrolled as one page.
  const main: Rect = {
    x: navW + 3,
    y: bodyTop,
    columns: Math.max(10, columns - navW - 5),
    rows: bodyRows,
  }
  K.area = main
  const name = PARTS[state.part].name
  const head = headLines(name, main.columns)
  const p = palette(state.view.skin, s, state.view.surface)
  K.p = p
  const stageW = stageWidth()
  const page = PAGES[name]?.() ?? []
  const innerX = main.x + 3
  const innerW = stageW - 6
  const headTop = 1
  const stageTop = headTop + head.length + 1
  const laid = layRows(page, innerX, 0, innerW, rows >= 40)
  const stageH = laid.height + 4
  const total = stageTop + stageH + 3
  const maxScroll = Math.max(0, total - main.rows)
  state.scroll = Math.max(0, Math.min(state.scroll, maxScroll))
  const off = main.y - state.scroll
  const visible = (y: number, h: number) => y >= main.y && y + h <= main.y + main.rows

  // Head lines: whole lines only.
  head.forEach((line, i) => {
    const y = off + headTop + i
    if (!visible(y, 1)) return
    if (line.style === 'lights') return drawLights(frame, main.x, y, line, main)
    const style =
      line.style === 'name'
        ? { fg: c.ink, bold: true, bg: c.ground }
        : line.style === 'strong'
          ? { fg: c.ink, bold: true, bg: c.ground }
          : line.style === 'meta' || line.style === 'note'
            ? { fg: line.style === 'meta' ? c.quiet : c.ink, bg: c.ground }
            : { fg: c.ink, bg: c.ground }
    text(frame, main.x, y, line.text, style, main)
    if (line.code) {
      const [from, n] = line.code
      text(frame, main.x + from, y, line.text.slice(from, from + n), { ...style, bg: c.line }, main)
    }
  })

  // The stage: its surface's ground and hairline (the tokens sheet paints .sr-stage by data-surface).
  const sy = off + stageTop
  const stage: Rect = { x: main.x, y: sy, columns: stageW, rows: stageH }
  const edge = p.border
  for (let y = 0; y < stageH; y++) {
    const yy = sy + y
    if (!visible(yy, 1)) continue
    const fillRow = ' '.repeat(Math.max(0, stageW - 2))
    if (y === 0)
      text(frame, stage.x, yy, `╭${'─'.repeat(stageW - 2)}╮`, { fg: edge, bg: c.ground }, main)
    else if (y === stageH - 1)
      text(frame, stage.x, yy, `╰${'─'.repeat(stageW - 2)}╯`, { fg: edge, bg: c.ground }, main)
    else {
      text(frame, stage.x, yy, '│', { fg: edge, bg: c.ground }, main)
      text(frame, stage.x + 1, yy, fillRow, { bg: p.background }, main)
      text(frame, stage.x + stageW - 1, yy, '│', { fg: edge, bg: c.ground }, main)
    }
  }
  const empty: Rect = { x: 0, y: 0, columns: 0, rows: 0 }
  const rowOff = sy + 2
  for (const row of laid.rows) {
    if (row.label) {
      const ly = rowOff + row.labelY
      if (visible(ly, 1))
        text(
          frame,
          innerX,
          ly,
          truncate(row.label, innerW),
          { fg: p.mutedForeground, bg: p.background },
          main,
        )
    }
    for (const { item, rect } of row.placed) {
      const r = { ...rect, y: rect.y + rowOff }
      const m = item.margin ?? 0
      // A control wholly in view draws; one cut by the edge draws nothing (no half a box), but is still
      // there, so Tab reaches it and the page scrolls it into view.
      K.clip = visible(r.y - m, r.rows + m * 2) ? main : empty
      const before = frame.focusables.length
      item.draw(frame, r)
      // Whatever this item made focusable lives at its rect: the page scrolls there when it takes the focus.
      // The whole item, with its margin, since a control is drawn only when all of it is in view.
      for (const f of frame.focusables.slice(before))
        K.places.set(f.id, {
          x: r.x - m,
          y: r.y - m,
          columns: r.columns + m * 2,
          rows: r.rows + m * 2,
        })
    }
  }
  K.clip = main
  const markupY = sy + stageH + 1
  if (visible(markupY, 1))
    text(
      frame,
      main.x,
      markupY,
      `▸ Markup: parts/${name}/example.html (in js/packages/barkui)`,
      { fg: c.quiet, bg: c.ground },
      main,
    )

  // Overlays: open lists, dialogs, tooltips, over the whole screen.
  K.clip = frame.rect
  for (const layer of K.layers) layer()

  // Scrollbar: where the page is, in the line's grey, one cell wide.
  if (maxScroll > 0) {
    const h = Math.max(1, Math.floor((main.rows * main.rows) / total))
    const at = Math.floor(((main.rows - h) * state.scroll) / maxScroll)
    for (let y = 0; y < main.rows; y++)
      text(frame, columns - 1, main.y + y, y >= at && y < at + h ? '┃' : ' ', {
        fg: c.quiet,
        bg: c.ground,
      })
  }
  hairline(frame, 0, footY - 0, 0)
  footer(frame, footY, columns)

  // The focused control in view: scroll to it when Tab moved past the edge.
  const focusedAt = K.places.get(frame.focused)
  if (focusedAt) {
    const pad = 2
    if (focusedAt.y - pad < main.y) {
      state.scroll = Math.max(0, state.scroll - (main.y - focusedAt.y + pad))
      frame.redraw()
    } else if (focusedAt.y + focusedAt.rows + pad > main.y + main.rows) {
      state.scroll = Math.min(
        maxScroll,
        state.scroll + (focusedAt.y + focusedAt.rows + pad - main.y - main.rows),
      )
      frame.redraw()
    }
  }
}

function keys(key: Key, frame: Frame) {
  if (key.ctrl && key.name === 'char' && key.text === 'c') return quit()
  if (key.name === 'escape') {
    frame.focused = 'nav/list'
    return true
  }
  if (key.name === 'pagedown') return ((state.scroll += 8), true)
  if (key.name === 'pageup') return ((state.scroll = Math.max(0, state.scroll - 8)), true)
  if (key.name === 'char' && !key.ctrl && !key.alt) {
    if (/^[1-5]$/.test(key.text)) return (cycle(Number(key.text) - 1), true)
    if (key.text === ']') return (choosePart(state.part + 1), true)
    if (key.text === '[') return (choosePart(state.part - 1), true)
    if (key.text === 'q') return quit()
  }
  if (isEnter(key) && frame.focused === 'nav/list') {
    const next = frame.focusables.find((f) => f.id !== 'nav/list')
    if (next) frame.focused = next.id
    return true
  }
  return false
}

function quit() {
  state.quit = true
  stop?.()
  return true
}
let stop: (() => void) | null = null

export const options: AppOptions = { view, keys, mouse: true }

function argv(flag: string) {
  const at = process.argv.indexOf(flag)
  return at > 0 ? process.argv[at + 1] : undefined
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const want = argv('--part')
  if (want)
    state.part = Math.max(
      0,
      PARTS.findIndex((p) => p.name === want),
    )
  for (const sw of SWITCHES) {
    const v = argv(`--${sw.key}`)
    if (v && (sw.values as readonly string[]).includes(v))
      (state.view as unknown as Record<string, string>)[sw.key] = v
  }
  const app = runApp(options)
  stop = () => app.exit(0)
}
