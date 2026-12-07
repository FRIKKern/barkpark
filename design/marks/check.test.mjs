// design/marks/check.test.mjs — planted-fault self-test for design/marks/emit.mjs and check.mjs.
// Zero-dep (node:test + node:assert). Run: node design/marks/check.test.mjs
//
// Proves the marks gate actually fails non-zero on:
//   1. malformed hex colours (including #e557xa and #e5577x) before emission and on non-finite contrast ratios;
//   2. corrupted ICO headers/directories (including 16-bit type 0 at byte offset 2) and out-of-bounds payloads;
//   3. corrupted ICNS headers (magic, total length) and chunk headers/bounds (including zero-length chunks);
//   4. PNG chunk ordering violations (IDAT before PLTE/tRNS, non-contiguous IDAT, missing PLTE for indexed);
//   5. invalid IHDR fields (compression/filter/interlace/color+bit-depth) and inflated scanline integrity faults;
//   6. indexed palette size / unpacked pixel index bounds (non-interlaced & Adam7, bit depths 1/2/4/8, filters 0..4);
//   7. strict tRNS byte lengths by color type (0/2/3) and rejection of unknown critical chunks (e.g. BOGZ).
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { deflateSync, inflateSync } from 'node:zlib'
import { contrastRatio, lum, parseIcns, parseIco, parsePng } from './check.mjs'
import { crc32, hsl, parseHexRgb } from './emit.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const designDir = dirname(here)
const sampleIco = readFileSync(join(here, 'out', 'barkpark', 'favicon.ico'))
const sampleIcns = readFileSync(join(here, 'out', 'barkpark', 'icon.icns'))
const samplePng = readFileSync(join(here, 'out', 'barkpark', 'icon-32.png'))

function withTempMarks(fn) {
  const root = mkdtempSync(join(tmpdir(), 'marks-gate-'))
  try {
    mkdirSync(join(root, 'barkui-skins'), { recursive: true })
    cpSync(join(designDir, 'barkui-skins', 'neutral.json'), join(root, 'barkui-skins', 'neutral.json'))
    cpSync(here, join(root, 'marks'), { recursive: true })
    return fn(join(root, 'marks'))
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

function runNode(scriptPath, args = []) {
  return spawnSync(process.execPath, [scriptPath, ...args], { encoding: 'utf8' })
}

function makePngChunk(type, data) {
  const t = Buffer.from(type, 'latin1')
  const len = Buffer.alloc(4)
  const crc = Buffer.alloc(4)
  len.writeUInt32BE(data.length, 0)
  crc.writeUInt32BE(crc32(Buffer.concat([t, data])), 0)
  return Buffer.concat([len, t, data, crc])
}

function splitPngChunks(buf) {
  const sig = buf.subarray(0, 8)
  const chunks = []
  let i = 8
  while (i < buf.length) {
    const len = buf.readUInt32BE(i)
    const type = buf.toString('latin1', i + 4, i + 8)
    const data = buf.subarray(i + 8, i + 8 + len)
    const raw = buf.subarray(i, i + 12 + len)
    chunks.push({ type, data, raw })
    i += 12 + len
  }
  return { sig, chunks }
}

function moveIdatBefore(pngBuf, targetType) {
  const { sig, chunks } = splitPngChunks(pngBuf)
  const idats = chunks.filter((c) => c.type === 'IDAT')
  const rest = chunks.filter((c) => c.type !== 'IDAT')
  const idx = rest.findIndex((c) => c.type === targetType)
  assert.notEqual(idx, -1, `expected ${targetType} chunk in PNG`)
  rest.splice(idx, 0, ...idats)
  return Buffer.concat([sig, ...rest.map((c) => c.raw)])
}

function replaceIcoEntryPng(icoBuf, entryIndex, transform) {
  const count = icoBuf.readUInt16LE(4)
  const header = Buffer.from(icoBuf.subarray(0, 6 + 16 * count))
  const payloads = []
  let offset = header.length
  for (let i = 0; i < count; i++) {
    const e = 6 + 16 * i
    const size = icoBuf.readUInt32LE(e + 8)
    const oldOffset = icoBuf.readUInt32LE(e + 12)
    let payload = icoBuf.subarray(oldOffset, oldOffset + size)
    if (i === entryIndex) payload = transform(payload)
    header.writeUInt32LE(payload.length, e + 8)
    header.writeUInt32LE(offset, e + 12)
    payloads.push(payload)
    offset += payload.length
  }
  return Buffer.concat([header, ...payloads])
}

function replaceIcnsChunkPng(icnsBuf, chunkIndex, transform) {
  const parts = []
  let i = 8
  let idx = 0
  while (i < icnsBuf.length) {
    const type = icnsBuf.subarray(i, i + 4)
    const len = icnsBuf.readUInt32BE(i + 4)
    let payload = icnsBuf.subarray(i + 8, i + len)
    if (idx === chunkIndex) payload = transform(payload)
    const h = Buffer.alloc(8)
    type.copy(h, 0)
    h.writeUInt32BE(payload.length + 8, 4)
    parts.push(Buffer.concat([h, payload]))
    i += len
    idx++
  }
  const top = Buffer.alloc(8)
  top.write('icns', 0, 'latin1')
  top.writeUInt32BE(8 + parts.reduce((s, p) => s + p.length, 0), 4)
  return Buffer.concat([top, ...parts])
}

function mutatePngIhdr(pngBuf, mutate) {
  const { sig, chunks } = splitPngChunks(pngBuf)
  const out = chunks.map((c) => {
    if (c.type !== 'IHDR') return c.raw
    const next = Buffer.from(c.data)
    mutate(next)
    return makePngChunk('IHDR', next)
  })
  return Buffer.concat([sig, ...out])
}

function mutatePngScanlines(pngBuf, mutate) {
  const { sig, chunks } = splitPngChunks(pngBuf)
  const raw = inflateSync(Buffer.concat(chunks.filter((c) => c.type === 'IDAT').map((c) => c.data)))
  const mutated = mutate(raw)
  let emittedIdat = false
  const out = []
  for (const c of chunks) {
    if (c.type === 'IDAT') {
      if (!emittedIdat) {
        out.push(makePngChunk('IDAT', deflateSync(mutated, { level: 9 })))
        emittedIdat = true
      }
    } else {
      out.push(c.raw)
    }
  }
  return Buffer.concat([sig, ...out])
}

test('clean copy passes check.mjs and emit.mjs', () => {
  withTempMarks((marksDir) => {
    const emitRes = runNode(join(marksDir, 'emit.mjs'))
    assert.equal(emitRes.status, 0, emitRes.stderr)
    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.equal(checkRes.status, 0, checkRes.stderr)
    assert.match(checkRes.stdout, /marks: all good/)
  })
})

test('planted fault: invalid hex color #e557xa fails emit.mjs and check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const chartsPath = join(marksDir, 'charts.mjs')
    const svgPath = join(marksDir, 'out', 'barkpark', 'mark.svg')
    const beforeSvg = readFileSync(svgPath, 'utf8')
    const src = readFileSync(chartsPath, 'utf8')
    const mutated = src.replace("export const TONGUE = '#e5577a'", "export const TONGUE = '#e557xa'")
    assert.notEqual(mutated, src, 'expected TONGUE declaration in charts.mjs')
    writeFileSync(chartsPath, mutated)

    const emitRes = runNode(join(marksDir, 'emit.mjs'), ['--write'])
    assert.notEqual(emitRes.status, 0, 'emit.mjs --write must fail non-zero on invalid hex color')
    assert.match(emitRes.stderr, /invalid hex TONGUE/i)
    assert.equal(readFileSync(svgPath, 'utf8'), beforeSvg, 'emit.mjs --write must not overwrite assets before validation')

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero instead of exiting 0 with NaN:1')
    assert.match(checkRes.stderr, /invalid colour "#e557xa"/i)
    assert.match(checkRes.stderr, /non-finite ratio/i)
  })
})

test('planted fault: trailing-garbage hex #e5577x fails emit.mjs and check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const chartsPath = join(marksDir, 'charts.mjs')
    const src = readFileSync(chartsPath, 'utf8')
    writeFileSync(chartsPath, src.replace("export const TONGUE = '#e5577a'", "export const TONGUE = '#e5577x'"))

    const emitRes = runNode(join(marksDir, 'emit.mjs'))
    assert.notEqual(emitRes.status, 0, 'emit.mjs must reject #e5577x')
    assert.match(emitRes.stderr, /invalid hex TONGUE/i)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must reject #e5577x')
    assert.match(checkRes.stderr, /invalid colour "#e5577x"/i)
  })
})

test('planted fault: favicon.ico with 16-bit type 0 at byte offset 2 fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const icoPath = join(marksDir, 'out', 'barkpark', 'favicon.ico')
    const broken = Buffer.from(readFileSync(icoPath))
    broken.writeUInt16LE(0, 2)
    writeFileSync(icoPath, broken)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on ICO type 0')
    assert.match(checkRes.stderr, /barkpark\/favicon\.ico: invalid ICO type 0/i)
  })
})

test('planted fault: corrupted icon.icns header fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const icnsPath = join(marksDir, 'out', 'barkpark', 'icon.icns')
    const broken = Buffer.from(readFileSync(icnsPath))
    broken.write('xxxx', 0, 'latin1')
    writeFileSync(icnsPath, broken)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on bad ICNS magic')
    assert.match(checkRes.stderr, /barkpark\/icon\.icns: invalid ICNS magic/i)
  })
})

test('color parsers and contrastRatio strictly reject invalid inputs', () => {
  for (const bad of ['#e557xa', '#e5577x', '#fff', 'e5577a', '#e5577aff', '', null, 123]) {
    assert.throws(() => parseHexRgb(bad, 'test'), /invalid hex test/i)
    assert.ok(Number.isNaN(lum(bad)), `lum(${String(bad)}) should be NaN`)
    assert.ok(!Number.isFinite(contrastRatio(bad, '#ffffff')), `contrastRatio(${String(bad)}) must be non-finite`)
  }
  for (const badHsl of ['bad', '0 150% 50%', '0 50% 101%', '0 50 50', '', null]) {
    assert.throws(() => hsl(badHsl, 'skin'), /invalid HSL skin/i)
  }
})

test('parseIco validates headers, counts, dimensions, and payload bounds', () => {
  assert.equal(typeof parseIco(sampleIco), 'string')

  const badReserved = Buffer.from(sampleIco)
  badReserved.writeUInt16LE(1, 0)
  assert.throws(() => parseIco(badReserved), /reserved header/i)

  const badType = Buffer.from(sampleIco)
  badType.writeUInt16LE(0, 2)
  assert.throws(() => parseIco(badType), /invalid ICO type 0/i)

  const zeroCount = Buffer.from(sampleIco)
  zeroCount.writeUInt16LE(0, 4)
  assert.throws(() => parseIco(zeroCount), /entry count 0/i)

  const hugeCount = Buffer.from(sampleIco)
  hugeCount.writeUInt16LE(50, 4)
  assert.throws(() => parseIco(hugeCount), /directory truncated/i)

  const badWidth = Buffer.from(sampleIco)
  badWidth[6] = 32
  assert.throws(() => parseIco(badWidth), /directory declares 32x16/i)

  const badOffset = Buffer.from(sampleIco)
  badOffset.writeUInt32LE(4, 6 + 12)
  assert.throws(() => parseIco(badOffset), /overlaps directory/i)

  const badSize = Buffer.from(sampleIco)
  badSize.writeUInt32LE(sampleIco.length, 6 + 8)
  assert.throws(() => parseIco(badSize), /exceeds file length/i)

  const trailing = Buffer.concat([sampleIco, Buffer.from([0x00])])
  assert.throws(() => parseIco(trailing), /trailing byte/i)
})

test('parseIcns validates magic, total length, and chunk headers/bounds', () => {
  assert.equal(typeof parseIcns(sampleIcns), 'string')

  const badMagic = Buffer.from(sampleIcns)
  badMagic.write('nope', 0, 'latin1')
  assert.throws(() => parseIcns(badMagic), /invalid ICNS magic/i)

  const badTotal = Buffer.from(sampleIcns)
  badTotal.writeUInt32BE(sampleIcns.length - 4, 4)
  assert.throws(() => parseIcns(badTotal), /total length/i)

  const zeroChunk = Buffer.from(sampleIcns)
  zeroChunk.writeUInt32BE(0, 12)
  assert.throws(() => parseIcns(zeroChunk), /invalid length 0/i)

  const tinyChunk = Buffer.from(sampleIcns)
  tinyChunk.writeUInt32BE(4, 12)
  assert.throws(() => parseIcns(tinyChunk), /invalid length 4/i)

  const overflowChunk = Buffer.from(sampleIcns)
  overflowChunk.writeUInt32BE(sampleIcns.length + 16, 12)
  assert.throws(() => parseIcns(overflowChunk), /exceeds file length/i)

  const wrongType = Buffer.from(sampleIcns)
  wrongType.write('ic08', 8, 'latin1')
  assert.throws(() => parseIcns(wrongType), /expects 256x256 PNG, got 128x128/i)
})

test('parsePng rejects corrupted signature, CRC, and trailing bytes', () => {
  assert.equal(parsePng(samplePng).width, 32)

  const badSig = Buffer.from(samplePng)
  badSig[0] = 0x00
  assert.throws(() => parsePng(badSig), /invalid PNG signature/i)

  const badCrc = Buffer.from(samplePng)
  badCrc[8 + 4 + 4 + 13] ^= 0xff
  assert.throws(() => parsePng(badCrc), /bad CRC/i)

  const trailing = Buffer.concat([samplePng, Buffer.from([0x00])])
  assert.throws(() => parsePng(trailing), /trailing byte/i)
})

test('planted fault: moving intact IDAT before PLTE fails check.mjs in standalone PNG, favicon.ico, and icon.icns', () => {
  withTempMarks((marksDir) => {
    const pngPath = join(marksDir, 'out', 'barkpark', 'icon-32.png')
    writeFileSync(pngPath, moveIdatBefore(readFileSync(pngPath), 'PLTE'))

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero when IDAT precedes PLTE in standalone PNG')
    assert.match(checkRes.stderr, /barkpark\/icon-32\.png:.*PLTE.*after IDAT/i)
  })

  withTempMarks((marksDir) => {
    const icoPath = join(marksDir, 'out', 'barkpark', 'favicon.ico')
    writeFileSync(icoPath, replaceIcoEntryPng(readFileSync(icoPath), 0, (p) => moveIdatBefore(p, 'PLTE')))

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero when IDAT precedes PLTE in favicon.ico')
    assert.match(checkRes.stderr, /barkpark\/favicon\.ico:.*PLTE.*after IDAT/i)
  })

  withTempMarks((marksDir) => {
    const icnsPath = join(marksDir, 'out', 'barkpark', 'icon.icns')
    writeFileSync(icnsPath, replaceIcnsChunkPng(readFileSync(icnsPath), 0, (p) => moveIdatBefore(p, 'PLTE')))

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero when IDAT precedes PLTE in icon.icns')
    assert.match(checkRes.stderr, /barkpark\/icon\.icns:.*PLTE.*after IDAT/i)
  })
})

test('planted fault: IHDR compression method 1 after emit.mjs --write fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const emitPath = join(marksDir, 'emit.mjs')
    const src = readFileSync(emitPath, 'utf8')
    const mutated = src.replace('head[8] = 8; head[9] = 3', 'head[8] = 8; head[9] = 3; head[10] = 1')
    assert.notEqual(mutated, src, 'expected IHDR setup in emit.mjs')
    writeFileSync(emitPath, mutated)

    const emitRes = runNode(emitPath, ['--write'])
    assert.equal(emitRes.status, 0, emitRes.stderr)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on IHDR compression method 1')
    assert.match(checkRes.stderr, /invalid compression method 1/i)
  })
})

test('planted fault: dropping 1 byte from raw scanlines before deflate fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const emitPath = join(marksDir, 'emit.mjs')
    const src = readFileSync(emitPath, 'utf8')
    const mutated = src.replace(
      'deflateSync(scanlines(g, px, cell), { level: 9 })',
      'deflateSync(scanlines(g, px, cell).subarray(0, -1), { level: 9 })',
    )
    assert.notEqual(mutated, src, 'expected deflateSync(scanlines(...)) in emit.mjs')
    writeFileSync(emitPath, mutated)

    const emitRes = runNode(emitPath, ['--write'])
    assert.equal(emitRes.status, 0, emitRes.stderr)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on inflated scanline length mismatch')
    assert.match(checkRes.stderr, /inflated scanline length/i)
  })
})

test('parsePng enforces strict chunk ordering, IHDR validity, and inflated scanline integrity', () => {
  // Chunk ordering
  assert.throws(() => parsePng(moveIdatBefore(samplePng, 'PLTE')), /PLTE.*after IDAT/i)
  assert.throws(() => parsePng(moveIdatBefore(samplePng, 'tRNS')), /tRNS.*after IDAT/i)

  const { sig, chunks } = splitPngChunks(samplePng)
  const plte = chunks.find((c) => c.type === 'PLTE')
  const trns = chunks.find((c) => c.type === 'tRNS')
  const idat = chunks.find((c) => c.type === 'IDAT')
  const ihdr = chunks.find((c) => c.type === 'IHDR')
  const iend = chunks.find((c) => c.type === 'IEND')

  // tRNS before PLTE
  assert.throws(
    () => parsePng(Buffer.concat([sig, ihdr.raw, trns.raw, plte.raw, idat.raw, iend.raw])),
    /tRNS.*before PLTE/i,
  )

  // Missing PLTE for indexed color type 3
  assert.throws(
    () => parsePng(Buffer.concat([sig, ihdr.raw, idat.raw, iend.raw])),
    /missing required PLTE/i,
  )

  // Non-contiguous IDAT chunks (ancillary chunk between two IDAT chunks)
  const splitAt = Math.floor(idat.data.length / 2)
  const idat1 = makePngChunk('IDAT', idat.data.subarray(0, splitAt))
  const idat2 = makePngChunk('IDAT', idat.data.subarray(splitAt))
  const textChunk = makePngChunk('tEXt', Buffer.from('k\0v', 'latin1'))
  assert.throws(
    () => parsePng(Buffer.concat([sig, ihdr.raw, plte.raw, trns.raw, idat1, textChunk, idat2, iend.raw])),
    /non-contiguous IDAT/i,
  )
  // Contiguous split IDAT chunks must still pass
  assert.equal(
    parsePng(Buffer.concat([sig, ihdr.raw, plte.raw, trns.raw, idat1, idat2, iend.raw])).width,
    32,
  )

  // IHDR validation
  assert.throws(() => parsePng(mutatePngIhdr(samplePng, (h) => { h[10] = 1 })), /invalid compression method 1/i)
  assert.throws(() => parsePng(mutatePngIhdr(samplePng, (h) => { h[11] = 1 })), /invalid filter method 1/i)
  assert.throws(() => parsePng(mutatePngIhdr(samplePng, (h) => { h[12] = 2 })), /invalid interlace method 2/i)
  assert.throws(() => parsePng(mutatePngIhdr(samplePng, (h) => { h[8] = 16 })), /invalid color type 3 \/ bit depth 16/i)
  assert.throws(() => parsePng(mutatePngIhdr(samplePng, (h) => { h[9] = 1 })), /invalid color type 1/i)

  // Inflated scanline integrity
  assert.throws(
    () => parsePng(mutatePngScanlines(samplePng, (raw) => raw.subarray(0, -1))),
    /inflated scanline length/i,
  )
  assert.throws(
    () => parsePng(mutatePngScanlines(samplePng, (raw) => {
      const next = Buffer.from(raw)
      next[0] = 5
      return next
    })),
    /invalid filter byte 5/i,
  )
})

function buildCustomPng({ width, height, bitDepth, colorType, interlace = 0, plte = null, trns = null, extraChunksBeforeIdat = [], rawScanlines }) {
  const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
  const ihdr = Buffer.alloc(13)
  ihdr.writeUInt32BE(width, 0)
  ihdr.writeUInt32BE(height, 4)
  ihdr[8] = bitDepth
  ihdr[9] = colorType
  ihdr[10] = 0
  ihdr[11] = 0
  ihdr[12] = interlace
  const chunks = [makePngChunk('IHDR', ihdr)]
  if (plte !== null) chunks.push(makePngChunk('PLTE', plte))
  if (trns !== null) chunks.push(makePngChunk('tRNS', trns))
  for (const c of extraChunksBeforeIdat) chunks.push(c)
  chunks.push(makePngChunk('IDAT', deflateSync(rawScanlines, { level: 9 })))
  chunks.push(makePngChunk('IEND', Buffer.alloc(0)))
  return Buffer.concat([PNG_SIG, ...chunks])
}

test('planted fault: scanline byte 6 -> 8 in barkpark/icon-32.png fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const pngPath = join(marksDir, 'out', 'barkpark', 'icon-32.png')
    const mutated = mutatePngScanlines(readFileSync(pngPath), (raw) => {
      const next = Buffer.from(raw)
      const idx = next.indexOf(6)
      assert.notEqual(idx, -1, 'expected palette index 6 in icon-32.png scanlines')
      next[idx] = 8
      return next
    })
    writeFileSync(pngPath, mutated)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on out-of-range palette index 8')
    assert.match(checkRes.stderr, /barkpark\/icon-32\.png:.*invalid palette index 8/i)
  })
})

test('planted fault: 9th tRNS entry appended to 8-entry palette fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const pngPath = join(marksDir, 'out', 'barkpark', 'icon-32.png')
    const { sig, chunks } = splitPngChunks(readFileSync(pngPath))
    const mutated = Buffer.concat([
      sig,
      ...chunks.map((c) => (c.type === 'tRNS' ? makePngChunk('tRNS', Buffer.concat([c.data, Buffer.from([255])])) : c.raw)),
    ])
    writeFileSync(pngPath, mutated)

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on 9-byte tRNS for 8-entry palette')
    assert.match(checkRes.stderr, /barkpark\/icon-32\.png:.*tRNS.*invalid length 9/i)
  })
})

test('planted fault: unknown critical chunk BOGZ before IDAT fails check.mjs non-zero', () => {
  withTempMarks((marksDir) => {
    const pngPath = join(marksDir, 'out', 'barkpark', 'icon-32.png')
    const { sig, chunks } = splitPngChunks(readFileSync(pngPath))
    const idatIdx = chunks.findIndex((c) => c.type === 'IDAT')
    assert.notEqual(idatIdx, -1)
    const out = chunks.map((c) => c.raw)
    out.splice(idatIdx, 0, makePngChunk('BOGZ', Buffer.alloc(0)))
    writeFileSync(pngPath, Buffer.concat([sig, ...out]))

    const checkRes = runNode(join(marksDir, 'check.mjs'))
    assert.notEqual(checkRes.status, 0, 'check.mjs must fail non-zero on unknown critical chunk BOGZ')
    assert.match(checkRes.stderr, /barkpark\/icon-32\.png:.*unknown critical chunk BOGZ/i)
  })
})

test('parsePng validates indexed palette size, unpacked pixel indices across bit depths, filters, and Adam7', () => {
  // 1-bit indexed PNG with 3 palette entries exceeds 2^1 = 2
  const oneBitThreePlte = buildCustomPng({
    width: 2,
    height: 1,
    bitDepth: 1,
    colorType: 3,
    plte: Buffer.alloc(3 * 3),
    rawScanlines: Buffer.from([0, 0x00]),
  })
  assert.throws(() => parsePng(oneBitThreePlte), /PLTE chunk has 3 entries, exceeding max 2 for bit depth 1/i)

  // 1-bit indexed PNG with 1 palette entry: pixel 1 has index 1 -> invalid; padding bits ignored when width=1
  const oneBitValidWithPad = buildCustomPng({
    width: 1,
    height: 1,
    bitDepth: 1,
    colorType: 3,
    plte: Buffer.alloc(1 * 3),
    rawScanlines: Buffer.from([0, 0x7f]), // MSB (pixel 0) is 0; remaining 7 padding bits are 1
  })
  assert.equal(parsePng(oneBitValidWithPad).width, 1)

  const oneBitBadIdx = buildCustomPng({
    width: 2,
    height: 1,
    bitDepth: 1,
    colorType: 3,
    plte: Buffer.alloc(1 * 3),
    rawScanlines: Buffer.from([0, 0x40]), // pixel 0 = 0, pixel 1 = 1 (>= 1)
  })
  assert.throws(() => parsePng(oneBitBadIdx), /scanline 0 pixel 1 has invalid palette index 1/i)

  // 2-bit indexed PNG with 3 palette entries: pixel value 3 is out of range
  const twoBitValid = buildCustomPng({
    width: 3,
    height: 1,
    bitDepth: 2,
    colorType: 3,
    plte: Buffer.alloc(3 * 3),
    rawScanlines: Buffer.from([0, (0 << 6) | (1 << 4) | (2 << 2) | 3]), // 4th crumb is padding
  })
  assert.equal(parsePng(twoBitValid).width, 3)

  const twoBitBadIdx = buildCustomPng({
    width: 4,
    height: 1,
    bitDepth: 2,
    colorType: 3,
    plte: Buffer.alloc(3 * 3),
    rawScanlines: Buffer.from([0, (0 << 6) | (1 << 4) | (2 << 2) | 3]),
  })
  assert.throws(() => parsePng(twoBitBadIdx), /scanline 0 pixel 3 has invalid palette index 3/i)

  // 4-bit indexed PNG with 5 palette entries: low nibble 5 is out of range
  const fourBitBadIdx = buildCustomPng({
    width: 2,
    height: 1,
    bitDepth: 4,
    colorType: 3,
    plte: Buffer.alloc(5 * 3),
    rawScanlines: Buffer.from([0, (4 << 4) | 5]),
  })
  assert.throws(() => parsePng(fourBitBadIdx), /scanline 0 pixel 1 has invalid palette index 5/i)

  // 8-bit indexed PNG with PNG filters (Sub=1, Up=2, Average=3, Paeth=4)
  // Filter 1 (Sub): raw bytes [5, 3] reconstruct to [5, 8] -> fails for 8-entry palette
  const subBad = buildCustomPng({
    width: 2,
    height: 1,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    rawScanlines: Buffer.from([1, 5, 3]),
  })
  assert.throws(() => parsePng(subBad), /scanline 0 pixel 1 has invalid palette index 8/i)

  // Filter 2 (Up): row 0 = [0, 5], row 1 raw = [2, 3] -> recon row 1 = [8] -> fails
  const upBad = buildCustomPng({
    width: 1,
    height: 2,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    rawScanlines: Buffer.from([0, 5, 2, 3]),
  })
  assert.throws(() => parsePng(upBad), /scanline 1 pixel 0 has invalid palette index 8/i)

  // Filter 3 (Average): row 0 = [6, 6], row 1 = [4, 3] raw -> pixel 0 recon = 4 + floor((0+6)/2) = 7 (valid),
  // pixel 1 recon = 3 + floor((7+6)/2) = 9 (invalid)
  const avgBad = buildCustomPng({
    width: 2,
    height: 2,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    rawScanlines: Buffer.from([0, 6, 6, 3, 4, 3]),
  })
  assert.throws(() => parsePng(avgBad), /scanline 1 pixel 1 has invalid palette index 9/i)

  // Filter 4 (Paeth): row 0 = [4, 6], row 1 = [5, 2] raw -> pixel 0: a=0,b=4,c=0 -> p=4 -> 5+4=9 (invalid)
  const paethBad = buildCustomPng({
    width: 2,
    height: 2,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    rawScanlines: Buffer.from([0, 4, 6, 4, 5, 2]),
  })
  assert.throws(() => parsePng(paethBad), /scanline 1 pixel 0 has invalid palette index 9/i)

  // Valid filtered 8-bit indexed PNG covering filters 0, 1, 2, 3, 4
  const validFiltered = buildCustomPng({
    width: 2,
    height: 5,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    rawScanlines: Buffer.from([
      0, 2, 4, // recon [2, 4]
      1, 1, 2, // recon [1, 3]
      2, 2, 2, // recon [3, 5]
      3, 2, 1, // pixel 0: 2+floor(3/2)=3; pixel 1: 1+floor((3+5)/2)=5
      4, 1, 1, // pixel 0: 1+paeth(0,3,0)=4; pixel 1: 1+paeth(4,5,3)=1+6=7
    ]),
  })
  assert.equal(parsePng(validFiltered).height, 5)

  // Adam7 interlaced 2x2 indexed 8-bit PNG:
  // Non-empty passes for 2x2: pass 1 (1x1), pass 6 (1x1), pass 7 (2x1) -> total 2 + 2 + 3 = 7 bytes
  const adam7Valid = buildCustomPng({
    width: 2,
    height: 2,
    bitDepth: 8,
    colorType: 3,
    interlace: 1,
    plte: Buffer.alloc(4 * 3),
    rawScanlines: Buffer.from([0, 1, 0, 2, 0, 3, 0]),
  })
  assert.equal(parsePng(adam7Valid).width, 2)

  const adam7Bad = buildCustomPng({
    width: 2,
    height: 2,
    bitDepth: 8,
    colorType: 3,
    interlace: 1,
    plte: Buffer.alloc(4 * 3),
    rawScanlines: Buffer.from([0, 1, 0, 2, 1, 3, 1]), // pass 7: Sub filter [3, 1] -> recon [3, 4] (4 >= 4)
  })
  assert.throws(() => parsePng(adam7Bad), /pass 3 scanline 0 pixel 1 has invalid palette index 4/i)
})

test('parsePng enforces strict tRNS byte length by color type and rejects unknown critical chunks', () => {
  // Color type 3: empty tRNS (0 bytes) and oversized tRNS (plteEntries + 1) rejected
  const indexedEmptyTrns = buildCustomPng({
    width: 1,
    height: 1,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(2 * 3),
    trns: Buffer.alloc(0),
    rawScanlines: Buffer.from([0, 0]),
  })
  assert.throws(() => parsePng(indexedEmptyTrns), /tRNS chunk has invalid length 0/i)

  const indexedOverTrns = buildCustomPng({
    width: 1,
    height: 1,
    bitDepth: 8,
    colorType: 3,
    plte: Buffer.alloc(8 * 3),
    trns: Buffer.from([0, 0, 0, 255, 0, 255, 255, 255, 255]),
    rawScanlines: Buffer.from([0, 0]),
  })
  assert.throws(() => parsePng(indexedOverTrns), /tRNS chunk has invalid length 9/i)

  // Color type 0 (grayscale): tRNS must be exactly 2 bytes
  assert.equal(
    parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 0,
      trns: Buffer.from([0, 0]),
      rawScanlines: Buffer.from([0, 0]),
    })).width,
    1,
  )
  assert.throws(
    () => parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 0,
      trns: Buffer.from([0]),
      rawScanlines: Buffer.from([0, 0]),
    })),
    /tRNS chunk has invalid length 1 for color type 0/i,
  )
  assert.throws(
    () => parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 0,
      trns: Buffer.from([0, 0, 0]),
      rawScanlines: Buffer.from([0, 0]),
    })),
    /tRNS chunk has invalid length 3 for color type 0/i,
  )

  // Color type 2 (truecolor): tRNS must be exactly 6 bytes
  assert.equal(
    parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 2,
      trns: Buffer.alloc(6),
      rawScanlines: Buffer.from([0, 0, 0, 0]),
    })).width,
    1,
  )
  assert.throws(
    () => parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 2,
      trns: Buffer.alloc(5),
      rawScanlines: Buffer.from([0, 0, 0, 0]),
    })),
    /tRNS chunk has invalid length 5 for color type 2/i,
  )
  assert.throws(
    () => parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 2,
      trns: Buffer.alloc(7),
      rawScanlines: Buffer.from([0, 0, 0, 0]),
    })),
    /tRNS chunk has invalid length 7 for color type 2/i,
  )

  // Unknown critical chunk BOGZ rejected; ancillary tEXt allowed
  assert.throws(
    () => parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 3,
      plte: Buffer.alloc(3),
      extraChunksBeforeIdat: [makePngChunk('BOGZ', Buffer.alloc(0))],
      rawScanlines: Buffer.from([0, 0]),
    })),
    /unknown critical chunk BOGZ/i,
  )
  assert.equal(
    parsePng(buildCustomPng({
      width: 1,
      height: 1,
      bitDepth: 8,
      colorType: 3,
      plte: Buffer.alloc(3),
      extraChunksBeforeIdat: [makePngChunk('tEXt', Buffer.from('k\0v', 'latin1'))],
      rawScanlines: Buffer.from([0, 0]),
    })).width,
    1,
  )
})
