// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The one source of BarkUI's pixel glyphs. Moved here from barkpark-supervision panel/v2/barkui/glyphs.mjs
// (main at d9c2205f6) unchanged, so an app that imported that copy imports this one the same way.
// build/dist.mjs ships this file as glyphs.mjs and draws glyphs.css (the --bark-glyph-* masks) from it.
//
// glyphs.mjs: Barkpark pixel glyphs, all on whole-pixel grids, drawn as SVG rects
// with shape-rendering crispEdges at integer sizes, so nothing blurs at 1x or 2x.
// '#' is a stitch. Marks are 8x8 (shown at 2px a stitch = 16px); digits are 5x7
// dot-matrix (4px a stitch, a 3px dot with a 1px gap, like the fleet panel's numbers).
export const MARKS = {
  // Status marks: four different SHAPES, so state never rides on colour alone.
  check: ['........', '.......#', '......##', '#....##.', '##..##..', '.####...', '..##....', '........'],
  // Warning: a filled triangle with its "!" knocked out (a solid sign, never mistaken for a lock or a house).
  warn: ['...#...', '..#.#..', '..#.#..', '.#.#.#.', '.#...#.', '#..#..#', '#######'],
  cross: ['##...##', '.##.##.', '..###..', '...#...', '..###..', '.##.##.', '##...##'],
  // Scheduled and queued: a pixel calendar (its own mark, not info's): two rings, a solid header, one marked day.
  // (Four symmetric days read as a face at 32px.) 8x8 like every mark: 16px in a row, 32px on an empty card.
  cal8: ['.#....#.', '########', '########', '#......#', '#...##.#', '#...##.#', '#......#', '########'],
  info: ['.######.', '#..##..#', '#......#', '#..##..#', '#..##..#', '#..##..#', '#......#', '.######.'],
  // 8x8 UI icons (replace UI SDK's vector icons): 16px at 2px a stitch.
  check8: ['........', '.......#', '......##', '#....##.', '##..##..', '.####...', '..##....', '........'],
  chev8: ['........', '........', '#......#', '.#....#.', '..#..#..', '...##...', '........', '........'],
  chevRight: ['.##....', '..##...', '...##..', '....##.', '...##..', '..##...', '.##....'],
  chevDown: ['.......', '#.....#', '##...##', '.##.##.', '..###..', '...#...', '.......'],
  x8: ['........', '.#....#.', '..#..#..', '...##...', '...##...', '..#..#..', '.#....#.', '........'],
  plus8: ['........', '...##...', '...##...', '.######.', '.######.', '...##...', '...##...', '........'],
  minus8: ['........', '........', '........', '.######.', '.######.', '........', '........', '........'],
  eye8: ['........', '..####..', '.#....#.', '#..##..#', '#..##..#', '.#....#.', '..####..', '........'],
  eyeoff8: ['#.......', '.#####..', '.##...#.', '#..#...#', '#...#..#', '.#...##.', '..####.#', '.......#'],
  bold8: ['........', '.#####..', '.##..##.', '.#####..', '.##..##.', '.##..##.', '.#####..', '........'],
  italic8: ['........', '...####.', '....##..', '...##...', '...##...', '..##....', '.####...', '........'],
  more8: ['........', '........', '........', '##.##.##', '##.##.##', '........', '........', '........'],
  // The current row in a list: a pixel return arrow (Enter picks this), not a triangle that reads as a submenu.
  enter8: ['........', '......##', '......##', '..#...##', '.##...##', '########', '.##.....', '..#.....'],
  // The tooltip's nub: a stepped point, 8x4 stitches.
  nub8: ['........', '........', '........', '........', '...##...', '..####..', '.######.', '########'],
  ring8: ['..####..', '.#....#.', '#......#', '#......#', '#......#', '#......#', '.#....#.', '..####..'],
  // Refresh: a full pixel ring with a clockwise arrowhead at top-right.
  refresh8: ['..####.#', '.#....##', '#....###', '#.......', '#......#', '#......#', '.#....#.', '..####..'],
  // Pending: a solid three-quarter arc, every stitch joined by a side (never broken like danger's dashed ring).
  // It turns in quarter steps, so it stays on the pixel grid.
  arc8: ['..####..', '.##..##.', '##....##', '#......#', '.......#', '......##', '.....##.', '....##..'],
  // Danger: a heavy pixel "!" (no frame). The x is close's alone; warning is the framed triangle, info the box.
  bang8: ['...##...', '...##...', '...##...', '...##...', '...##...', '........', '...##...', '...##...'],
  point8: ['..#.....', '..##....', '..###...', '..####..', '..###...', '..##....', '..#.....'],
  pencil: [
    '.....##.',
    '....#.##',
    '...#.#.#',
    '..#...#.',
    '.#...#..',
    '##..#...',
    '#.##....',
    '###.....',
  ],
  hourglass: ['########', '.#....#.', '..#..#..', '...##...', '...##...', '..#..#..', '.######.', '########'],
  unsaved: ['######..', '#..#..#.', '#..#...#', '######.#', '#......#', '#.####.#', '#.####.#', '########'],
  question: ['..####..', '.##..##.', '.....##.', '....##..', '...##...', '........', '...##...', '...##...'],
  // Controls (6x6 at 2px = 12px).
  x6: ['##..##', '.####.', '..##..', '.####.', '##..##', '......'],
  tick: ['.....#', '....##', '#..##.', '####..', '.##...'],
  dash: ['......', '......', '######', '######', '......', '......'],
  blob: ['.##.', '####', '####', '.##.'],
  paw: ['#.#.#', '.....', '.###.', '#####', '.###.'],
  chevron: ['#.....#', '##...##', '.##.##.', '..###..', '...#...'],
  close: ['##...##', '.##.##.', '..###..', '.##.##.', '##...##'],
  plus: ['..##..', '..##..', '######', '######', '..##..', '..##..'],
  search: ['.###...', '#...#..', '#...#..', '#...#..', '.####..', '....##.', '.....##', '.......'],
  bin: ['..##..', '######', '......', '.####.', '.#..#.', '.#..#.', '.####.'],
  lock: ['.....', '.###.', '#...#', '#...#', '#####', '##.##', '##.##', '#####'],
  bolt: ['.......', '..#.#..', '..#.#..', '.#####.', '.#####.', '..###..', '...#...', '...#...'],
  up: ['........', '...##...', '..####..', '.##..##.', '##....##', '........', '........', '........'],
  bone: ['##....##', '########', '##....##'],
}

export const DIGITS = {
  0: ['.###.', '#...#', '#...#', '#...#', '#...#', '#...#', '.###.'],
  1: ['..#..', '.##..', '..#..', '..#..', '..#..', '..#..', '.###.'],
  2: ['.###.', '#...#', '....#', '...#.', '..#..', '.#...', '#####'],
  3: ['####.', '....#', '....#', '.###.', '....#', '....#', '####.'],
  4: ['...#.', '..##.', '.#.#.', '#..#.', '#####', '...#.', '...#.'],
  5: ['#####', '#....', '####.', '....#', '....#', '#...#', '.###.'],
  6: ['..##.', '.#...', '#....', '####.', '#...#', '#...#', '.###.'],
  7: ['#####', '....#', '...#.', '..#..', '.#...', '.#...', '.#...'],
  8: ['.###.', '#...#', '#...#', '.###.', '#...#', '#...#', '.###.'],
  9: ['.###.', '#...#', '#...#', '.####', '....#', '....#', '.###.'],
  ',': ['..', '..', '..', '..', '..', '##', '.#', '#.'],
  '.': ['.', '.', '.', '.', '.', '.', '#'],
  '%': ['##..#', '##.#.', '...#.', '..#..', '.#...', '.#.##', '#..##'],
}

function rects(rows, cell, dot = cell) {
  const out = []
  rows.forEach((row, y) => {
    for (let x = 0; x < row.length; x++) if (row[x] === '#') out.push(`M${x * cell} ${y * cell}h${dot}v${dot}h-${dot}z`)
  })
  return out.join('')
}

// A mark at `cell` px a stitch. `cls` sets the colour via CSS (fill: currentColor by default).
export function mark(name, { cell = 2, cls = '', label = '' } = {}) {
  const rows = MARKS[name]
  const w = rows[0].length * cell, h = rows.length * cell
  const a11y = label ? `role="img" aria-label="${label}"` : 'aria-hidden="true"'
  return `<svg class="px px-${name} ${cls}" width="${w}" height="${h}" style="width:${w}px;height:${h}px" viewBox="0 0 ${w} ${h}" shape-rendering="crispEdges" ${a11y}><path fill="currentColor" d="${rects(rows, cell)}"/></svg>`
}

// Pixel numerals for hero numbers. The SVG is decorative; the real value is text for screen readers.
export function numerals(text, { cell = 5, dot = 5 } = {}) {
  const glyphs = [...text].map((c) => DIGITS[c]).filter(Boolean)
  let x = 0
  const paths = []
  const rowsMax = Math.max(...glyphs.map((g) => g.length))
  for (const g of glyphs) {
    const gw = g[0].length
    paths.push(`<g transform="translate(${x} 0)"><path fill="currentColor" d="${rects(g, cell, dot)}"/></g>`)
    x += gw * cell + cell
  }
  const w = x - cell, h = rowsMax * cell
  return `<span class="px-num"><svg width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" shape-rendering="crispEdges" aria-hidden="true">${paths.join('')}</svg><span class="sr" style="display:block;visibility:visible;position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap">${text}</span></span>`
}

// An SVG data URI of a glyph, for CSS masks (pixel tick in a checkbox, blob in a radio).
// A glyph turned a quarter (clockwise) n times: the pending arc's four frames are drawn, not rotated, so every
// frame lands on whole pixels.
export function turned(name, n) { let r = MARKS[name]; for (let k = 0; k < n; k++) r = r[0].split('').map((_, x) => r.map((row) => row[x]).reverse().join('')); return r }
export function maskRows(rows, cell = 2) { const w = rows[0].length * cell, h = rows.length * cell
  const svg = `<svg xmlns='http://www.w3.org/2000/svg' width='${w}' height='${h}' viewBox='0 0 ${w} ${h}' shape-rendering='crispEdges'><path d='${rects(rows, cell)}'/></svg>`
  return `url("data:image/svg+xml,${svg.replace(/#/g, '%23').replace(/</g, '%3C').replace(/>/g, '%3E')}")` }
export function maskUri(name, cell = 2) {
  const rows = MARKS[name]
  const w = rows[0].length * cell, h = rows.length * cell
  const svg = `<svg xmlns='http://www.w3.org/2000/svg' width='${w}' height='${h}' viewBox='0 0 ${w} ${h}' shape-rendering='crispEdges'><path d='${rects(rows, cell)}'/></svg>`
  return `url("data:image/svg+xml,${svg.replace(/#/g, '%23').replace(/</g, '%3C').replace(/>/g, '%3E')}")`
}
