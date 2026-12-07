// design/marks/emit.mjs — draws every Barkpark mark from charts.mjs into design/marks/out/. Zero-dep.
//   node design/marks/emit.mjs            print what would be written
//   node design/marks/emit.mjs --write    write out/ (and remove nothing else)
// check.mjs draws the same files in memory and compares them with out/, so out/ is never edited by hand.
//
// Per product, in out/<slug>/:
//   mark.svg            the dog, ink in light and dark (prefers-color-scheme), the tongue rose: the favicon
//   mark-current.svg    the dog in currentColor, the tongue rose: for a page that sets its own ink
//   favicon.ico         the dog at 16, 32 and 48 px in light ink: the fallback for a browser with no SVG favicon
//   tile.svg            the app icon: the ink tile, the dog knocked out in white, the tongue rose; in dark the ring
//   icon-<px>.png       the app icon at 1024, 512, 256, 192, 180, 128 and 32 px
//   icon-dark-<px>.png  the same with the faint ring, for a dark home screen or dock
//   icon.icns           the macOS icon (128 to 1024 px)
// And for Barkpark itself: lockup.svg (the dog with BARKPARK beside it) and lockup-stack.svg (the word under it).
import { deflateSync } from 'node:zlib'
import { mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { DOG_ON_TILE, FAMILY, GRID, LOCKUP, RING, TILE, TONGUE, WORDMARK } from './charts.mjs'

const here = dirname(fileURLToPath(import.meta.url))
export const OUT = join(here, 'out')
export const ICON_SIZES = [1024, 512, 256, 192, 180, 128, 32]
export const ICO_SIZES = [16, 32, 48]
const ICNS = [['ic07', 128], ['ic08', 256], ['ic09', 512], ['ic10', 1024]]

// ---- colours: the ink and the ground come from BarkUI's neutral skin, so the marks follow it ----------------------
export const HEX_COLOR = /^#[0-9a-fA-F]{6}$/
const HSL_COLOR = /^(-?\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)%\s+(\d+(?:\.\d+)?)%$/
export function parseHexRgb(hex, name = 'colour') {
  if (typeof hex !== 'string' || !HEX_COLOR.test(hex)) {
    throw new Error(`invalid hex ${name}: ${JSON.stringify(hex)} (expected #rrggbb)`)
  }
  return [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16))
}
export function hsl(s, name = 'colour') {
  if (typeof s !== 'string') throw new Error(`invalid HSL ${name}: ${JSON.stringify(s)}`)
  const m = s.trim().match(HSL_COLOR)
  if (!m) throw new Error(`invalid HSL ${name}: ${JSON.stringify(s)}`)
  const [, h, sat, l] = m.map(Number)
  if (!Number.isFinite(h) || !Number.isFinite(sat) || !Number.isFinite(l) || sat < 0 || sat > 100 || l < 0 || l > 100) {
    throw new Error(`invalid HSL ${name}: ${JSON.stringify(s)}`)
  }
  const S = sat / 100, L = l / 100, k = (n) => (((n + h / 30) % 12) + 12) % 12, a = S * Math.min(L, 1 - L)
  const f = (n) => L - a * Math.max(-1, Math.min(k(n) - 3, 9 - k(n), 1))
  const hex = '#' + [0, 8, 4].map((n) => Math.round(f(n) * 255).toString(16).padStart(2, '0')).join('')
  parseHexRgb(hex, name)
  return hex
}
const neutral = JSON.parse(readFileSync(join(here, '..', 'barkui-skins', 'neutral.json'), 'utf8')).modes
export const INK = { light: hsl(neutral.light.ink, 'INK.light'), dark: hsl(neutral.dark.ink, 'INK.dark') }
export const GROUND = { light: hsl(neutral.light.bg, 'GROUND.light'), dark: hsl(neutral.dark.bg, 'GROUND.dark') }
export function validateColors(colors = {
  'INK.light': INK.light,
  'INK.dark': INK.dark,
  'GROUND.light': GROUND.light,
  'GROUND.dark': GROUND.dark,
  TONGUE,
  DOG_ON_TILE,
  RING,
}) {
  for (const [name, value] of Object.entries(colors)) parseHexRgb(value, name)
}

// ---- grids: rows of tones, 0 bare, 3 ink, 5 tongue, 6 dog on the tile, 7 ring -----------------------------------------
export const cells = (rows) => rows.map((r) => [...r].map((c) => (c === '#' ? 3 : c === '+' ? 5 : 0)))
export function tileBox() {
  const n = TILE.cells, c = TILE.corner, inset = (i) => c[Math.min(i, n - 1 - i)] ?? 0
  return Array.from({ length: n }, (_, y) => Array.from({ length: n }, (_, x) => (x >= inset(y) && x < n - inset(y) ? 3 : 0)))
}
/** The app icon's grid: the tile, the dog knocked out (6), the tongue (5); with `ring`, the tile's outermost stitches 7. */
export function tileGrid(rows, ring = false) {
  const b = tileBox(), n = b.length, o = (n - GRID) / 2
  const out = b.map((r, y) => r.map((t, x) => (t && ring && [[0, 1], [0, -1], [1, 0], [-1, 0]].some(([dx, dy]) => !b[y + dy]?.[x + dx]) ? 7 : t)))
  cells(rows).forEach((r, y) => r.forEach((t, x) => { if (t === 3) out[o + y][o + x] = 6; else if (t === 5) out[o + y][o + x] = 5 }))
  return out
}
export function lockRow() {
  const m = cells(FAMILY[0].rows), w = cells(WORDMARK), W = GRID + LOCKUP.gap + w[0].length
  const out = m.map((r) => [...r, ...Array(W - GRID).fill(0)])
  w.forEach((r, y) => r.forEach((t, x) => { if (t) out[GRID - w.length + y][GRID + LOCKUP.gap + x] = t }))
  return out
}
export function lockStack() {
  const m = cells(FAMILY[0].rows), w = cells(WORDMARK), W = w[0].length, x0 = Math.floor((W - GRID) / 2)
  const out = Array.from({ length: GRID + LOCKUP.stackGap + w.length }, () => Array(W).fill(0))
  m.forEach((r, y) => r.forEach((t, x) => { if (t) out[y][x0 + x] = t }))
  w.forEach((r, y) => r.forEach((t, x) => { if (t) out[GRID + LOCKUP.stackGap + y][x] = t }))
  return out
}

// ---- SVG ----------------------------------------------------------------------------------------------------------------
function path(g, tone) {
  let d = ''
  g.forEach((r, y) => { for (let x = 0; x < r.length;) { if (r[x] !== tone) { x++; continue } let e = x; while (e < r.length && r[e] === tone) e++; d += `M${x} ${y}h${e - x}v1h-${e - x}z`; x = e } })
  return d
}
const modes = (rules) => `<style>${rules.light}@media (prefers-color-scheme:dark){${rules.dark}}</style>`
function svg(g, title, body) {
  const w = g[0].length, h = g.length
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}" width="${w}" height="${h}" shape-rendering="crispEdges" role="img"><title>${title}</title>${body}</svg>\n`
}
const inkSvg = (g, title) => svg(g, title, modes({ light: `.i{fill:${INK.light}}`, dark: `.i{fill:${INK.dark}}` }) + `<path class="i" d="${path(g, 3)}"/>` + (path(g, 5) ? `<path fill="${TONGUE}" d="${path(g, 5)}"/>` : ''))
const currentSvg = (g, title) => svg(g, title, `<path fill="currentColor" d="${path(g, 3)}"/><path fill="${TONGUE}" d="${path(g, 5)}"/>`)
function tileSvg(rows, title) {
  const g = tileGrid(rows, true), tile = g.map((r) => r.map((t) => (t === 7 ? 3 : t)))
  return svg(g, title, modes({ light: `.t,.r{fill:${INK.light}}`, dark: `.r{fill:${RING}}` }) +
    `<path class="t" d="${path(tile, 3)}"/><path class="r" d="${path(g, 7)}"/><path fill="${DOG_ON_TILE}" d="${path(g, 6)}"/><path fill="${TONGUE}" d="${path(g, 5)}"/>`)
}

// ---- PNG (indexed, 8 bits a pixel), ICO and ICNS ------------------------------------------------------------------------
const CRC = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0 })
export const crc32 = (buf) => { let c = 0xffffffff; for (const b of buf) c = CRC[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0 }
function chunk(type, data) {
  const t = Buffer.from(type, 'latin1'), len = Buffer.alloc(4), crc = Buffer.alloc(4)
  len.writeUInt32BE(data.length); crc.writeUInt32BE(crc32(Buffer.concat([t, data])))
  return Buffer.concat([len, t, data, crc])
}
/** Raw scanlines (a filter byte of 0, then one palette index a pixel) of a grid drawn at `cell` px a stitch, centred. */
export function scanlines(g, px, cell) {
  const n = g.length * cell, o = Math.floor((px - n) / 2), line = px + 1, raw = Buffer.alloc(line * px)
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) raw[(o + y) * line + 1 + o + x] = g[Math.floor(y / cell)][Math.floor(x / cell)]
  return raw
}
/** Tones as palette entries: 0 clear, 3 ink, 5 tongue, 6 the dog on the tile, 7 the ring. */
function palette() {
  return [
    [0, 0, 0], [0, 0, 0], [0, 0, 0],
    parseHexRgb(INK.light, 'INK.light'),
    [0, 0, 0],
    parseHexRgb(TONGUE, 'TONGUE'),
    parseHexRgb(DOG_ON_TILE, 'DOG_ON_TILE'),
    parseHexRgb(RING, 'RING'),
  ]
}
export function png(g, px, cell) {
  const head = Buffer.alloc(13)
  head.writeUInt32BE(px, 0); head.writeUInt32BE(px, 4); head[8] = 8; head[9] = 3
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', head), chunk('PLTE', Buffer.from(palette().flat())),
    chunk('tRNS', Buffer.from([0, 0, 0, 255, 0, 255, 255, 255])), chunk('IDAT', deflateSync(scanlines(g, px, cell), { level: 9 })), chunk('IEND', Buffer.alloc(0))])
}
export const iconCell = (px) => Math.floor((px * TILE.share) / TILE.cells)
function ico(g) {
  const pics = ICO_SIZES.map((px) => png(g, px, px / GRID)), head = Buffer.alloc(6 + 16 * pics.length)
  head.writeUInt16LE(1, 2); head.writeUInt16LE(pics.length, 4)
  let at = head.length
  pics.forEach((p, i) => { const e = 6 + 16 * i, px = ICO_SIZES[i]; head[e] = px; head[e + 1] = px; head.writeUInt16LE(1, e + 4); head.writeUInt16LE(32, e + 6); head.writeUInt32LE(p.length, e + 8); head.writeUInt32LE(at, e + 12); at += p.length })
  return Buffer.concat([head, ...pics])
}
function icns(rows) {
  const parts = ICNS.map(([type, px]) => { const p = png(tileGrid(rows), px, iconCell(px)), h = Buffer.alloc(8); h.write(type, 0, 'latin1'); h.writeUInt32BE(p.length + 8, 4); return Buffer.concat([h, p]) })
  const h = Buffer.alloc(8); h.write('icns', 0, 'latin1'); h.writeUInt32BE(8 + parts.reduce((s, p) => s + p.length, 0), 4)
  return Buffer.concat([h, ...parts])
}

/** Every file of out/, as a Map of path (relative to out/) to its bytes. */
export function build() {
  validateColors()
  const files = new Map()
  for (const p of FAMILY) {
    const g = cells(p.rows), put = (f, b) => files.set(`${p.slug}/${f}`, Buffer.isBuffer(b) ? b : Buffer.from(b))
    put('mark.svg', inkSvg(g, p.name))
    put('mark-current.svg', currentSvg(g, p.name))
    put('favicon.ico', ico(g))
    put('tile.svg', tileSvg(p.rows, p.name))
    for (const px of ICON_SIZES) {
      put(`icon-${px}.png`, png(tileGrid(p.rows), px, iconCell(px)))
      put(`icon-dark-${px}.png`, png(tileGrid(p.rows, true), px, iconCell(px)))
    }
    put('icon.icns', icns(p.rows))
  }
  files.set('barkpark/lockup.svg', Buffer.from(inkSvg(lockRow(), 'Barkpark')))
  files.set('barkpark/lockup-stack.svg', Buffer.from(inkSvg(lockStack(), 'Barkpark')))
  return files
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const files = build(), write = process.argv.includes('--write')
  let bytes = 0
  for (const [f, b] of files) { bytes += b.length; if (write) { mkdirSync(dirname(join(OUT, f)), { recursive: true }); writeFileSync(join(OUT, f), b) } }
  console.log(`marks: ${files.size} files, ${bytes} bytes${write ? ', written to design/marks/out/' : ' (dry run; --write to write)'}`)
}
