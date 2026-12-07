// design/marks/check.test.mjs — planted-fault self-test for design/marks/emit.mjs and check.mjs.
// Zero-dep (node:test + node:assert). Run: node design/marks/check.test.mjs
//
// Proves the marks gate actually fails non-zero on:
//   1. malformed hex colours (including #e557xa and #e5577x) before emission and on non-finite contrast ratios;
//   2. corrupted ICO headers/directories (including 16-bit type 0 at byte offset 2) and out-of-bounds payloads;
//   3. corrupted ICNS headers (magic, total length) and chunk headers/bounds (including zero-length chunks).
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { contrastRatio, lum, parseIcns, parseIco, parsePng } from './check.mjs'
import { hsl, parseHexRgb } from './emit.mjs'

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
