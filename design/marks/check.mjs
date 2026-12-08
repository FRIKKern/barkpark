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
import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'
import { CLOSE_PAIRS, FAMILY, GRID, HEAD, RING, DOG_ON_TILE, TILE, TONGUE, WORDMARK } from './charts.mjs'
import { GROUND, HEX_COLOR, ICON_SIZES, INK, OUT, build, cells, crc32, iconCell, tileBox } from './emit.mjs'

const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
const ICNS_SIZES = { ic07: 128, ic08: 256, ic09: 512, ic10: 1024 }
const PNG_COLOR_TYPES = {
  0: { samples: 1, depths: new Set([1, 2, 4, 8, 16]) },
  2: { samples: 3, depths: new Set([8, 16]) },
  3: { samples: 1, depths: new Set([1, 2, 4, 8]) },
  4: { samples: 2, depths: new Set([8, 16]) },
  6: { samples: 4, depths: new Set([8, 16]) },
}
const ADAM7_PASSES = [
  [0, 8, 0, 8],
  [4, 8, 0, 8],
  [0, 4, 4, 8],
  [2, 4, 0, 4],
  [0, 2, 2, 4],
  [1, 2, 0, 2],
  [0, 1, 1, 2],
]

function paethPredictor(a, b, c) {
  const p = a + b - c
  const pa = Math.abs(p - a)
  const pb = Math.abs(p - b)
  const pc = Math.abs(p - c)
  if (pa <= pb && pa <= pc) return a
  if (pb <= pc) return b
  return c
}

function unfilterScanline(filterByte, raw, prev, curr, bpp) {
  const len = raw.length
  if (filterByte === 0) {
    curr.set(raw)
  } else if (filterByte === 1) {
    for (let x = 0; x < len; x++) {
      const a = x >= bpp ? curr[x - bpp] : 0
      curr[x] = (raw[x] + a) & 0xff
    }
  } else if (filterByte === 2) {
    for (let x = 0; x < len; x++) {
      const b = prev ? prev[x] : 0
      curr[x] = (raw[x] + b) & 0xff
    }
  } else if (filterByte === 3) {
    for (let x = 0; x < len; x++) {
      const a = x >= bpp ? curr[x - bpp] : 0
      const b = prev ? prev[x] : 0
      curr[x] = (raw[x] + ((a + b) >> 1)) & 0xff
    }
  } else if (filterByte === 4) {
    for (let x = 0; x < len; x++) {
      const a = x >= bpp ? curr[x - bpp] : 0
      const b = prev ? prev[x] : 0
      const c = prev && x >= bpp ? prev[x - bpp] : 0
      curr[x] = (raw[x] + paethPredictor(a, b, c)) & 0xff
    }
  }
}

function validateIndexedPass(pixels, offset, passW, passH, bitDepth, plteEntries, passLabel = '') {
  const dataBytes = Math.ceil((passW * bitDepth) / 8)
  const rowBytes = 1 + dataBytes
  const bpp = 1
  const pixelsPerByte = 8 / bitDepth
  const mask = (1 << bitDepth) - 1
  let prev = null
  let curr = new Uint8Array(dataBytes)
  const spare = new Uint8Array(dataBytes)
  for (let y = 0; y < passH; y++) {
    const rowStart = offset + y * rowBytes
    const filterByte = pixels[rowStart]
    if (filterByte > 4) {
      throw new Error(`PNG ${passLabel}scanline ${y} has invalid filter byte ${filterByte} (expected 0..4)`)
    }
    unfilterScanline(filterByte, pixels.subarray(rowStart + 1, rowStart + rowBytes), prev, curr, bpp)
    for (let x = 0; x < passW; x++) {
      const byte = curr[Math.floor(x / pixelsPerByte)]
      const shift = (pixelsPerByte - 1 - (x % pixelsPerByte)) * bitDepth
      const idx = (byte >> shift) & mask
      if (idx >= plteEntries) {
        throw new Error(`PNG ${passLabel}scanline ${y} pixel ${x} has invalid palette index ${idx} (palette has ${plteEntries} entries)`)
      }
    }
    const nextCurr = prev || spare
    prev = curr
    curr = nextCurr
  }
}

export function lum(h) {
  if (typeof h !== 'string' || !HEX_COLOR.test(h)) return NaN
  const [r, g, b] = [1, 3, 5]
    .map((i) => parseInt(h.slice(i, i + 2), 16) / 255)
    .map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4))
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

export function contrastRatio(a, b) {
  const la = lum(a), lb = lum(b)
  if (!Number.isFinite(la) || !Number.isFinite(lb)) return NaN
  const [x, y] = la >= lb ? [la, lb] : [lb, la]
  return (x + 0.05) / (y + 0.05)
}

export function parsePng(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 8) throw new Error('PNG too short')
  if (!buf.subarray(0, 8).equals(PNG_SIG)) throw new Error('invalid PNG signature')
  const idat = [], meta = []
  let width = 0, height = 0, bitDepth = 0, colorType = -1, interlace = 0, samples = 0, plteEntries = 0
  let sawIhdr = false, sawPlte = false, sawTrns = false, sawIdat = false, idatEnded = false, sawIend = false
  let i = 8
  while (i < buf.length) {
    if (i + 12 > buf.length) throw new Error(`PNG chunk header truncated at offset ${i}`)
    const len = buf.readUInt32BE(i)
    const type = buf.toString('latin1', i + 4, i + 8)
    if (i + 12 + len > buf.length) throw new Error(`PNG chunk ${type} at ${i} overflows buffer (${len} bytes)`)
    const storedCrc = buf.readUInt32BE(i + 8 + len)
    const actualCrc = crc32(buf.subarray(i + 4, i + 8 + len))
    if (storedCrc !== actualCrc) throw new Error(`PNG chunk ${type} at ${i} has bad CRC`)
    const data = buf.subarray(i + 8, i + 8 + len)
    if (!sawIhdr) {
      if (type !== 'IHDR' || len !== 13) throw new Error(`PNG must start with 13-byte IHDR (got ${type}, ${len} bytes)`)
      width = data.readUInt32BE(0)
      height = data.readUInt32BE(4)
      if (width < 1 || height < 1 || width > 0x7fffffff || height > 0x7fffffff) {
        throw new Error(`PNG IHDR has invalid dimensions ${width}x${height}`)
      }
      bitDepth = data[8]
      colorType = data[9]
      const compression = data[10]
      const filter = data[11]
      interlace = data[12]
      const spec = PNG_COLOR_TYPES[colorType]
      if (!spec || !spec.depths.has(bitDepth)) {
        throw new Error(`PNG IHDR has invalid color type ${colorType} / bit depth ${bitDepth}`)
      }
      if (compression !== 0) throw new Error(`PNG IHDR has invalid compression method ${compression} (expected 0)`)
      if (filter !== 0) throw new Error(`PNG IHDR has invalid filter method ${filter} (expected 0)`)
      if (interlace !== 0 && interlace !== 1) throw new Error(`PNG IHDR has invalid interlace method ${interlace} (expected 0 or 1)`)
      samples = spec.samples
      sawIhdr = true
      meta.push(type, data.toString('hex'))
      i += 12 + len
      continue
    }
    if (type === 'IHDR') throw new Error(`PNG has duplicate IHDR chunk at offset ${i}`)
    if (type === 'IDAT') {
      if (idatEnded) throw new Error(`PNG has non-contiguous IDAT chunk at offset ${i}`)
      sawIdat = true
      idat.push(data)
    } else {
      if (sawIdat) idatEnded = true
      if (type === 'PLTE') {
        if (sawPlte) throw new Error(`PNG has duplicate PLTE chunk at offset ${i}`)
        if (sawTrns) throw new Error(`PNG PLTE chunk at offset ${i} appears after tRNS`)
        if (sawIdat) throw new Error(`PNG PLTE chunk at offset ${i} appears after IDAT`)
        if (colorType === 0 || colorType === 4) throw new Error(`PNG PLTE chunk is forbidden for color type ${colorType}`)
        if (len === 0 || len % 3 !== 0 || len > 256 * 3) throw new Error(`PNG PLTE chunk has invalid length ${len}`)
        plteEntries = len / 3
        if (colorType === 3 && plteEntries > (1 << bitDepth)) {
          throw new Error(`PNG PLTE chunk has ${plteEntries} entries, exceeding max ${1 << bitDepth} for bit depth ${bitDepth}`)
        }
        sawPlte = true
        meta.push(type, data.toString('hex'))
      } else if (type === 'tRNS') {
        if (sawTrns) throw new Error(`PNG has duplicate tRNS chunk at offset ${i}`)
        if (sawIdat) throw new Error(`PNG tRNS chunk at offset ${i} appears after IDAT`)
        if (colorType === 3 && !sawPlte) throw new Error(`PNG tRNS chunk at offset ${i} appears before PLTE`)
        if (colorType === 4 || colorType === 6) throw new Error(`PNG tRNS chunk is forbidden for color type ${colorType}`)
        if (colorType === 3 && (len < 1 || len > plteEntries)) {
          throw new Error(`PNG tRNS chunk has invalid length ${len} for ${plteEntries}-entry palette (expected 1..${plteEntries})`)
        }
        if (colorType === 0 && len !== 2) {
          throw new Error(`PNG tRNS chunk has invalid length ${len} for color type 0 (expected 2)`)
        }
        if (colorType === 2 && len !== 6) {
          throw new Error(`PNG tRNS chunk has invalid length ${len} for color type 2 (expected 6)`)
        }
        sawTrns = true
        meta.push(type, data.toString('hex'))
      } else if (type === 'IEND') {
        if (len !== 0) throw new Error(`PNG IEND must be empty (got ${len} bytes)`)
        sawIend = true
        i += 12 + len
        break
      } else {
        if ((type.charCodeAt(0) & 0x20) === 0) {
          throw new Error(`PNG has unknown critical chunk ${type} at offset ${i}`)
        }
        meta.push(type, data.toString('hex'))
      }
    }
    i += 12 + len
  }
  if (!sawIhdr) throw new Error('PNG missing IHDR')
  if (!sawIend) throw new Error('PNG missing IEND')
  if (i !== buf.length) throw new Error(`PNG has ${buf.length - i} trailing byte(s) after IEND`)
  if (colorType === 3 && !sawPlte) throw new Error('PNG indexed-color image missing required PLTE chunk')
  if (!idat.length) throw new Error('PNG missing IDAT')
  let pixels
  try {
    pixels = inflateSync(Buffer.concat(idat))
  } catch (err) {
    throw new Error(`PNG IDAT inflate failed: ${err.message}`)
  }
  if (interlace === 0) {
    const rowBytes = 1 + Math.ceil((width * samples * bitDepth) / 8)
    const expectedLen = height * rowBytes
    if (pixels.length !== expectedLen) {
      throw new Error(`PNG inflated scanline length ${pixels.length} does not match expected ${expectedLen} (${width}x${height})`)
    }
    if (colorType === 3) {
      validateIndexedPass(pixels, 0, width, height, bitDepth, plteEntries)
    } else {
      for (let y = 0; y < height; y++) {
        const filterByte = pixels[y * rowBytes]
        if (filterByte > 4) throw new Error(`PNG scanline ${y} has invalid filter byte ${filterByte} (expected 0..4)`)
      }
    }
  } else {
    const passes = []
    let expectedLen = 0
    for (const [x0, dx, y0, dy] of ADAM7_PASSES) {
      const passW = Math.ceil((width - x0) / dx)
      const passH = Math.ceil((height - y0) / dy)
      if (passW > 0 && passH > 0) {
        const rowBytes = 1 + Math.ceil((passW * samples * bitDepth) / 8)
        passes.push([passW, passH, rowBytes])
        expectedLen += passH * rowBytes
      }
    }
    if (pixels.length !== expectedLen) {
      throw new Error(`PNG inflated scanline length ${pixels.length} does not match expected ${expectedLen} (${width}x${height} interlaced)`)
    }
    let offset = 0
    for (let p = 0; p < passes.length; p++) {
      const [passW, passH, rowBytes] = passes[p]
      if (colorType === 3) {
        validateIndexedPass(pixels, offset, passW, passH, bitDepth, plteEntries, `pass ${p + 1} `)
        offset += passH * rowBytes
      } else {
        for (let y = 0; y < passH; y++) {
          const filterByte = pixels[offset]
          if (filterByte > 4) throw new Error(`PNG pass ${p + 1} scanline ${y} has invalid filter byte ${filterByte} (expected 0..4)`)
          offset += rowBytes
        }
      }
    }
  }
  return { width, height, sig: meta.join(':') + '|' + pixels.toString('hex') }
}

export function parseIco(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 6) throw new Error('ICO too short')
  const reserved = buf.readUInt16LE(0)
  if (reserved !== 0) throw new Error(`invalid ICO reserved header ${reserved} (expected 0)`)
  const type = buf.readUInt16LE(2)
  if (type !== 1) throw new Error(`invalid ICO type ${type} (expected 1)`)
  const count = buf.readUInt16LE(4)
  if (count < 1) throw new Error(`invalid ICO entry count ${count} (expected >= 1)`)
  const dirEnd = 6 + 16 * count
  if (dirEnd > buf.length) throw new Error(`ICO directory truncated: need ${dirEnd} bytes for ${count} entries, got ${buf.length}`)
  const entries = []
  const ranges = []
  for (let i = 0; i < count; i++) {
    const e = 6 + 16 * i
    const width = buf[e] === 0 ? 256 : buf[e]
    const height = buf[e + 1] === 0 ? 256 : buf[e + 1]
    const colorCount = buf[e + 2]
    const entryReserved = buf[e + 3]
    if (entryReserved !== 0) throw new Error(`ICO entry ${i}: invalid reserved byte ${entryReserved} (expected 0)`)
    const planes = buf.readUInt16LE(e + 4)
    const bitCount = buf.readUInt16LE(e + 6)
    const size = buf.readUInt32LE(e + 8)
    const offset = buf.readUInt32LE(e + 12)
    if (size < 1) throw new Error(`ICO entry ${i}: payload size must be > 0`)
    if (offset < dirEnd) throw new Error(`ICO entry ${i}: offset ${offset} overlaps directory (min ${dirEnd})`)
    if (offset + size > buf.length) throw new Error(`ICO entry ${i}: payload [${offset}, ${offset + size}) exceeds file length ${buf.length}`)
    ranges.push([offset, offset + size, i])
    let png
    try {
      png = parsePng(buf.subarray(offset, offset + size))
    } catch (err) {
      throw new Error(`ICO entry ${i}: ${err.message}`)
    }
    if (png.width !== width || png.height !== height) {
      throw new Error(`ICO entry ${i}: directory declares ${width}x${height} but PNG is ${png.width}x${png.height}`)
    }
    entries.push(`${width}x${height}:${colorCount}:${planes}:${bitCount}:${png.sig}`)
  }
  ranges.sort((a, b) => a[0] - b[0])
  let cursor = dirEnd
  for (const [start, end, idx] of ranges) {
    if (start < cursor) throw new Error(`ICO entry ${idx}: payload overlaps previous entry at offset ${start}`)
    if (start > cursor) throw new Error(`ICO has ${start - cursor} unreferenced byte(s) before entry ${idx}`)
    cursor = end
  }
  if (cursor !== buf.length) throw new Error(`ICO has ${buf.length - cursor} trailing byte(s)`)
  return `ico:${count}:${entries.join('/')}`
}

export function parseIcns(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 8) throw new Error('ICNS too short')
  const magic = buf.toString('latin1', 0, 4)
  if (magic !== 'icns') throw new Error(`invalid ICNS magic ${JSON.stringify(magic)} (expected "icns")`)
  const totalLen = buf.readUInt32BE(4)
  if (totalLen !== buf.length) throw new Error(`invalid ICNS total length ${totalLen} (file is ${buf.length} bytes)`)
  const chunks = []
  let i = 8
  while (i < buf.length) {
    if (i + 8 > buf.length) throw new Error(`ICNS chunk header truncated at offset ${i}`)
    const type = buf.toString('latin1', i, i + 4)
    if (!/^[ -~]{4}$/.test(type)) throw new Error(`ICNS chunk at ${i} has invalid type ${buf.subarray(i, i + 4).toString('hex')}`)
    const len = buf.readUInt32BE(i + 4)
    if (len < 8) throw new Error(`ICNS chunk ${type} at ${i}: invalid length ${len} (min 8)`)
    if (i + len > buf.length) throw new Error(`ICNS chunk ${type} at ${i}: length ${len} exceeds file length ${buf.length}`)
    if (len === 8) throw new Error(`ICNS chunk ${type} at ${i}: empty payload`)
    let png
    try {
      png = parsePng(buf.subarray(i + 8, i + len))
    } catch (err) {
      throw new Error(`ICNS chunk ${type} at ${i}: ${err.message}`)
    }
    const expectedPx = ICNS_SIZES[type]
    if (expectedPx && (png.width !== expectedPx || png.height !== expectedPx)) {
      throw new Error(`ICNS chunk ${type} expects ${expectedPx}x${expectedPx} PNG, got ${png.width}x${png.height}`)
    }
    chunks.push(`${type}:${png.width}x${png.height}:${png.sig}`)
    i += len
  }
  if (!chunks.length) throw new Error('ICNS has no icon chunks')
  return `icns:${chunks.join('/')}`
}

/** What a file shows: an SVG's bytes; a PNG's header chunks and pixels; an ICO's or ICNS's validated container and each PNG's. */
export function shows(f, b) {
  if (f.endsWith('.png')) return parsePng(b).sig
  if (f.endsWith('.ico')) return parseIco(b)
  if (f.endsWith('.icns')) return parseIcns(b)
  return b.toString('hex')
}

export function runCheck() {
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
const readings = []
const need = (what, a, b, min) => {
  if (typeof a !== 'string' || !HEX_COLOR.test(a)) fail(`contrast: ${what} has invalid colour ${JSON.stringify(a)} (expected #rrggbb)`)
  if (typeof b !== 'string' || !HEX_COLOR.test(b)) fail(`contrast: ${what} has invalid colour ${JSON.stringify(b)} (expected #rrggbb)`)
  const r = contrastRatio(a, b)
  readings.push(`${what} ${Number.isFinite(r) ? r.toFixed(2) : 'NaN'}:1`)
  if (!Number.isFinite(r)) fail(`contrast: ${what} has non-finite ratio (${r}), needs ${min}:1`)
  else if (r < min) fail(`contrast: ${what} ${r.toFixed(2)}:1, needs ${min}:1`)
}
for (const m of ['light', 'dark']) { need(`ink on the ${m} ground`, INK[m], GROUND[m], 4.5); need(`tongue on the ${m} ground`, TONGUE, GROUND[m], 3) }
need('tongue on the ink tile', TONGUE, INK.light, 3)
need('dog on the ink tile', DOG_ON_TILE, INK.light, 4.5)
need('ring on the dark ground', RING, GROUND.dark, 3)
pass(`contrast: ${readings.join('; ')}`)

// 6. out/ is what emit.mjs draws
try {
  const want = build(), have = new Set()
  const walk = (d) => (existsSync(d) ? readdirSync(d).flatMap((f) => (statSync(join(d, f)).isDirectory() ? walk(join(d, f)) : [relative(OUT, join(d, f))])) : [])
  for (const f of walk(OUT)) { have.add(f); if (!want.has(f)) fail(`out/${f}: emit.mjs does not draw it`) }
  for (const [f, b] of want) {
    if (!have.has(f)) { fail(`out/${f}: missing (node design/marks/emit.mjs --write)`); continue }
    let wantSig, haveSig
    try { wantSig = shows(f, b) } catch (err) { fail(`emit/${f}: ${err.message}`); continue }
    try { haveSig = shows(f, readFileSync(join(OUT, f))) } catch (err) { fail(`out/${f}: ${err.message}`); continue }
    if (haveSig !== wantSig) fail(`out/${f}: differs from what emit.mjs draws (node design/marks/emit.mjs --write)`)
  }
  pass(`out/: ${want.size} files, each what emit.mjs draws`)
} catch (err) {
  fail(`emit: ${err.message}`)
}

if (faults.length) { console.error(`marks: ${faults.length} fault(s)\n- ${faults.join('\n- ')}`); process.exit(1) }
console.log(`marks: all good\n- ${held.join('\n- ')}`)
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  runCheck()
}
