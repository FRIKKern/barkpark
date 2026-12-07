// design/marks/check.test.mjs — planted-fault self-test for design/marks/emit.mjs and check.mjs.
// Zero-dep (node:test + node:assert). Run: node design/marks/check.test.mjs
//
// Proves the marks gate actually fails non-zero on:
//   1. malformed hex colours (including #e557xa and #e5577x) before emission and on non-finite contrast ratios;
//   2. corrupted ICO headers/directories (including 16-bit type 0 at byte offset 2) and out-of-bounds payloads;
//   3. corrupted ICNS headers (magic, total length) and chunk headers/bounds (including zero-length chunks);
//   4. PNG chunk ordering violations (IDAT before PLTE/tRNS, non-contiguous IDAT, missing PLTE for indexed);
//   5. invalid IHDR fields (compression/filter/interlace/color+bit-depth) and inflated scanline integrity faults.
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
