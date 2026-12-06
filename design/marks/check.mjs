// design/marks/check.mjs — proves the dog family and the files drawn from it. Zero-dep, no browser.
//   node design/marks/check.mjs     exit 1 and every fault by name, or one line per rule that holds
// What it proves:
//   1. one family: every pose is 16 by 16, faces right, carries the sitting dog's head stitch for stitch, has exactly
//      one tongue stitch, under the jaw and hanging clear, and stands on its last row (the leap apart);
//   2. apart: every two poses differ by at least a sixth of the grid (43 stitches), so they read apart at 16 px, but
//      a pair named in CLOSE_PAIRS, which must sit at exactly its named distance;
//   3. the wordmark is eight letters with two bare columns between each;
//   4. the tile: 24 stitches with the full corner, the dog inside it, a whole px a stitch on every icon canvas;
//   5. contrast, against BarkUI's neutral skin: the ink 4.5:1 on its ground in light and dark; the tongue 3:1 on both
//      grounds and on the ink tile; the dog on the tile 4.5:1; the tile's dark-mode ring 3:1 on the dark ground;
//   6. out/ holds exactly what emit.mjs draws: SVGs byte for byte, every PNG (alone, in the .ico and in the .icns)
//      pixel for pixel, and no file more or less.
import { inflateSync } from 'node:zlib'
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { join, relative } from 'node:path'
import { CLOSE_PAIRS, FAMILY, GRID, HEAD, RING, DOG_ON_TILE, TILE, TONGUE, WORDMARK } from './charts.mjs'
import { GROUND, ICON_SIZES, INK, OUT, build, cells, iconCell, tileBox } from './emit.mjs'

const faults = [], held = []
const fail = (s) => faults.push(s), pass = (s) => held.push(s)

// 1. one family
const mascot = cells(FAMILY.find((p) => p.slug === HEAD.from).rows)
const head = mascot.slice(HEAD.y, HEAD.y + HEAD.h).map((r) => r.slice(HEAD.x, HEAD.x + HEAD.w))
function findHead(g) {
  for (let y = 0; y + HEAD.h <= g.length; y++) for (let x = 0; x + HEAD.w <= g[0].length; x++)
    if (head.every((r, j) => r.every((t, i) => g[y + j][x + i] === t))) return [x, y]
  return null
}
const slugs = new Set()
for (const p of FAMILY) {
  if (slugs.has(p.slug)) fail(`${p.slug}: named twice`); slugs.add(p.slug)
  if (p.rows.length !== GRID || p.rows.some((r) => r.length !== GRID || /[^.#+]/.test(r))) { fail(`${p.slug}: not ${GRID} rows of ${GRID} stitches of . # +`); continue }
  const g = cells(p.rows), tongues = g.flatMap((r, y) => r.flatMap((t, x) => (t === 5 ? [[x, y]] : [])))
  if (tongues.length !== 1) fail(`${p.slug}: ${tongues.length} tongue stitches, not one`)
  const at = findHead(g)
  if (!at) fail(`${p.slug}: the sitting dog's head is not in it stitch for stitch`)
  else if (tongues.length === 1) {
    const [tx, ty] = [at[0] + 5, at[1] + HEAD.h], [x, y] = tongues[0]
    if (x !== tx || y !== ty) fail(`${p.slug}: the tongue at ${x},${y} is not under the jaw at ${tx},${ty}`)
    else if (!g[ty - 1][tx] || g[ty][tx - 1]) fail(`${p.slug}: the tongue does not hang clear below the jaw`)
  }
  const right = (r) => r.lastIndexOf(3)
  if (right(head[4]) !== Math.max(...head.map(right))) fail('the head does not face right')
  if (!g[GRID - 1].some(Boolean) && p.says !== 'leaps') fail(`${p.slug}: its feet are not on the last row`)
}
pass(`one family: ${FAMILY.length} poses, 16 by 16, one head, one tongue under the jaw, facing right`)

// 2. apart
const MIN = Math.ceil((GRID * GRID) / 6)
let closest = [Infinity, '']
for (let a = 0; a < FAMILY.length; a++) for (let b = a + 1; b < FAMILY.length; b++) {
  const A = cells(FAMILY[a].rows), B = cells(FAMILY[b].rows)
  const d = A.reduce((s, r, y) => s + r.filter((t, x) => !!t !== !!B[y][x]).length, 0)
  const pair = `${FAMILY[a].slug}|${FAMILY[b].slug}`, close = CLOSE_PAIRS[pair]
  if (close) { if (d !== close.stitches) fail(`${pair}: differ by ${d} stitches, CLOSE_PAIRS says ${close.stitches}`); continue }
  if (d < MIN) fail(`${FAMILY[a].slug} and ${FAMILY[b].slug} differ by ${d} stitches, under ${MIN}`)
  if (d < closest[0]) closest = [d, `${FAMILY[a].slug} and ${FAMILY[b].slug}`]
}
for (const pair of Object.keys(CLOSE_PAIRS)) { const [a, b] = pair.split('|'); if (!slugs.has(a) || !slugs.has(b)) fail(`CLOSE_PAIRS names ${pair}, not two poses`) }
pass(`apart: every pair differs by ${MIN} stitches or more (closest ${closest[0]}, ${closest[1]}), but ${Object.entries(CLOSE_PAIRS).map(([p, c]) => `${p} at ${c.stitches}`).join(', ')}, each with its reason`)

// 3. the wordmark
{
  const w = cells(WORDMARK), W = w[0].length, bare = Array.from({ length: W }, (_, x) => w.every((r) => !r[x]))
  if (w.some((r) => r.length !== W)) fail('wordmark: rows of different widths')
  const runs = []; for (let x = 0; x < W;) { let e = x; while (e < W && bare[e] === bare[x]) e++; runs.push([bare[x], e - x]); x = e }
  const letters = runs.filter(([b]) => !b).length, gaps = runs.filter(([b]) => b)
  if (letters !== 8 || runs[0][0] || runs.at(-1)[0] || gaps.some(([, n]) => n !== 2)) fail(`wordmark: ${letters} letters, gaps ${gaps.map(([, n]) => n)}, not eight letters two bare columns apart`)
  pass(`the wordmark: BARKPARK, ${W} by ${w.length}, eight letters two bare columns apart`)
}

// 4. the tile
{
  const b = tileBox(), o = (TILE.cells - GRID) / 2
  if (o !== Math.floor(o)) fail('tile: the dog is not centred on whole stitches')
  for (const p of FAMILY) cells(p.rows).forEach((r, y) => r.forEach((t, x) => { if (t && !b[o + y][o + x]) fail(`tile: ${p.slug} leaves the tile at ${x},${y}`) }))
  for (const px of ICON_SIZES) { const c = iconCell(px); if (c < 1 || c * TILE.cells > px) fail(`tile: ${px} px gives ${c} px a stitch`) }
  pass(`the tile: ${TILE.cells} stitches, the full corner, every dog inside, whole px from ${Math.min(...ICON_SIZES)} to ${Math.max(...ICON_SIZES)} px`)
}

// 5. contrast
const lum = (h) => { const [r, g, b] = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255).map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)); return 0.2126 * r + 0.7152 * g + 0.0722 * b }
const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05) }
const readings = []
const need = (what, a, b, min) => { const r = ratio(a, b); readings.push(`${what} ${r.toFixed(2)}:1`); if (r < min) fail(`contrast: ${what} ${r.toFixed(2)}:1, needs ${min}:1`) }
for (const m of ['light', 'dark']) { need(`ink on the ${m} ground`, INK[m], GROUND[m], 4.5); need(`tongue on the ${m} ground`, TONGUE, GROUND[m], 3) }
need('tongue on the ink tile', TONGUE, INK.light, 3)
need('dog on the ink tile', DOG_ON_TILE, INK.light, 4.5)
need('ring on the dark ground', RING, GROUND.dark, 3)
pass(`contrast: ${readings.join('; ')}`)

// 6. out/ is what emit.mjs draws
const pngPixels = (buf, at = 0) => {
  if (buf.readUInt32BE(at) !== 0x89504e47) return null
  const idat = [], meta = []
  for (let i = at + 8; i < buf.length;) {
    const len = buf.readUInt32BE(i), type = buf.toString('latin1', i + 4, i + 8), data = buf.subarray(i + 8, i + 8 + len)
    if (type === 'IDAT') idat.push(data); else if (type !== 'IEND') meta.push(type, data.toString('hex'))
    i += 12 + len; if (type === 'IEND') break
  }
  return meta.join(':') + '|' + inflateSync(Buffer.concat(idat)).toString('hex')
}
/** What a file shows: an SVG's bytes; a PNG's header chunks and pixels; an ICO's or ICNS's directory and each PNG's. */
function shows(f, b) {
  if (f.endsWith('.png')) return pngPixels(b)
  if (f.endsWith('.ico')) { const n = b.readUInt16LE(4); return Array.from({ length: n }, (_, i) => { const e = 6 + 16 * i; return `${b[e]}:${pngPixels(b, b.readUInt32LE(e + 12))}` }).join('/') }
  if (f.endsWith('.icns')) { const out = []; for (let i = 8; i < b.length;) { const len = b.readUInt32BE(i + 4); out.push(`${b.toString('latin1', i, i + 4)}:${pngPixels(b, i + 8)}`); i += len } return out.join('/') }
  return b.toString('hex')
}
{
  const want = build(), have = new Set()
  const walk = (d) => (existsSync(d) ? readdirSync(d).flatMap((f) => (statSync(join(d, f)).isDirectory() ? walk(join(d, f)) : [relative(OUT, join(d, f))])) : [])
  for (const f of walk(OUT)) { have.add(f); if (!want.has(f)) fail(`out/${f}: emit.mjs does not draw it`) }
  for (const [f, b] of want) {
    if (!have.has(f)) { fail(`out/${f}: missing (node design/marks/emit.mjs --write)`); continue }
    if (shows(f, readFileSync(join(OUT, f))) !== shows(f, b)) fail(`out/${f}: differs from what emit.mjs draws (node design/marks/emit.mjs --write)`)
  }
  pass(`out/: ${want.size} files, each what emit.mjs draws`)
}

if (faults.length) { console.error(`marks: ${faults.length} fault(s)\n- ${faults.join('\n- ')}`); process.exit(1) }
console.log(`marks: all good\n- ${held.join('\n- ')}`)
