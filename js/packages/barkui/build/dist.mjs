// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// node build/dist.mjs [--out <dir>] [--sha <commit>] [--zip]
//
// BarkUI for an app with no build step, layout v1: the sheet of skins, the faces, the parts' stylesheet, the pixel
// glyphs as masks and as a module, the dog mark, their licences, the usage page and changelog, a check an app runs
// on its copy, and manifest.json (version, load order, every file's size and sha256). The same sources and commit
// give the same bytes, zip included. Every piece is read from its one source here; nothing is copied twice.
import { execFileSync } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import { linkSync, lstatSync, mkdirSync, readFileSync, readdirSync, unlinkSync, writeFileSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'
import { inPartsLayer, lintPartCss } from './css-lint.mjs'
import { discoverParts, partsDir } from './parts.mjs'
import { toolsSheet } from './tools-sheet.mjs'
import { zipBytes } from './zip.mjs'
import { DIGITS, MARKS, maskRows, maskUri } from '../glyphs/pixel.mjs'
import { installedUiSdkVersion, readWebCss, webCssPath } from '../sdk/assets.mjs'

const root = join(import.meta.dirname, '..')
const repoRoot = join(root, '..', '..', '..')
const tokensPath = join(repoRoot, 'api', 'priv', 'barkui', 'tokens.css')
const marksDir = join(repoRoot, 'design', 'marks', 'out', 'barkpark')
const fontsDir = join(root, 'fonts')
export const LAYOUT = 'v1'
export const LAYERS = '@layer ui-sdk, bark-base, bark-parts, bark-corner, bark-focus;'
/** The order an app links the sheets in; glyphs.css only when it draws pixel glyphs. */
export const LOAD_ORDER = ['tokens.css', 'fonts.css', 'barkui.css', 'glyphs.css']
/** The one sheet for tools on top of another page, instead of tokens.css and barkui.css. */
export const TOOLS_SHEET = 'barkui-tools.css'
export const defaultOut = join(root, 'dist', LAYOUT)
// UI SDK's icon names, pointed at the pixel marks the panel's overhaul copy drew, while apps move to --bark-glyph-*.
export const UI_ICON_ALIASES = { check: 'check8', chevron: 'chev8', x: 'x8', plus: 'plus8', minus: 'minus8', eye: 'eye8', 'eye-off': 'eyeoff8' }
const NUMERAL_NAMES = { ',': 'comma', '.': 'period', '%': 'percent' }
export const glyphName = (name) => name.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)
const head = (version, what) => `/* BarkUI ${version}: ${what}. Built by js/packages/barkui/build/dist.mjs; do not edit. USING.md says how to load it. */`

/** The package version and the commit, e.g. 0.0.0-bc1942da70. A tree with changes under the package, the sheet or
    the marks says so with -dirty, so a release is never cut from bytes no commit holds. */
export function distVersion(sha) {
  const { version } = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'))
  if (sha) return `${version}-${sha}`
  const git = (...args) => execFileSync('git', ['-C', repoRoot, ...args], { encoding: 'utf8' }).trim()
  const dirty = git('status', '--porcelain', '--', ...[root, tokensPath, marksDir].map((p) => relative(repoRoot, p)))
  return `${version}-${git('rev-parse', '--short=10', 'HEAD')}${dirty ? '-dirty' : ''}`
}

/** UI SDK's sheet, the base styles and every part, in their layers. No showroom pins: those are the showroom's own. */
function partsSheet(version, parts) {
  const lint = parts.flatMap((p) => lintPartCss(p.css).map((f) => `parts/${p.name}/part.css ${f}`))
  if (lint.length) throw new Error(`part.css may only read --ui-* and --bark-* colours:\n  ${lint.join('\n  ')}`)
  return [
    head(version, 'UI SDK, the base styles and every part'),
    LAYERS,
    `/* UI SDK ${installedUiSdkVersion()}, its web sheet */\n${readWebCss().trimEnd()}`,
    `/* css/base.css: the page, type, corners and the one focus ring */\n${readFileSync(join(root, 'css', 'base.css'), 'utf8').trimEnd()}`,
    ...parts.map((p) => `/* parts/${p.name}/part.css */\n${inPartsLayer(p.css.trimEnd())}`),
  ].join('\n\n') + '\n'
}

/** The same sheets for tools that stand on top of another page: nothing in it reaches outside [data-barkui]. */
export function toolsFile(version, parts) {
  const sheet = toolsSheet([
    [readFileSync(tokensPath, 'utf8'), null],
    [readWebCss(), null],
    [readFileSync(join(root, 'css', 'base.css'), 'utf8'), null],
    ...parts.map((p) => [p.css, 'bark-parts']),
    [readFileSync(join(root, 'css', 'tools.css'), 'utf8'), 'tools'],
  ])
  return `${head(version, `for tools on top of another page; UI SDK ${installedUiSdkVersion()} is in it`)}\n${sheet}`
}

/** Every pixel glyph as a mask, --bark-glyph-<name>, and UI SDK's --ui-icon-* names as aliases of some of them. */
function glyphSheet(version) {
  const masks = [
    ...Object.keys(MARKS).map((name) => [glyphName(name), maskUri(name)]),
    ...Object.entries(DIGITS).map(([c, rows]) => [`num-${NUMERAL_NAMES[c] ?? c}`, maskRows(rows)]),
  ]
  const names = masks.map(([name]) => name)
  const twice = names.find((name, i) => names.indexOf(name) !== i)
  if (twice) throw new Error(`two glyphs are named --bark-glyph-${twice}`)
  for (const mark of Object.values(UI_ICON_ALIASES)) if (!MARKS[mark]) throw new Error(`no pixel mark ${mark} for an --ui-icon-* alias`)
  return [
    head(version, 'the pixel glyphs as masks (glyphs.mjs draws the same marks as SVG)'),
    ':root {',
    ...masks.map(([name, uri]) => `  --bark-glyph-${name}: ${uri};`),
    '  /* UI SDK\'s icon names, kept as aliases for now: read --bark-glyph-* in new code. */',
    ...Object.entries(UI_ICON_ALIASES).map(([icon, mark]) => `  --ui-icon-${icon}: var(--bark-glyph-${glyphName(mark)});`),
    '}',
    '',
  ].join('\n')
}

const fontNames = (css) => [...css.matchAll(/url\("fonts\/([^"]+)"\)/g)].map((m) => m[1])

/** Every file of the distributable, path to bytes, sorted by path, manifest.json last. */
export function distFiles({ sha, dir = partsDir } = {}) {
  const version = distVersion(sha)
  const parts = discoverParts(dir)
  const fontsCss = readFileSync(join(fontsDir, 'fonts.css'), 'utf8').replace(/url\("([^"/]+)"\)/g, 'url("fonts/$1")')
  const faces = fontNames(fontsCss)
  const licences = [
    ...readdirSync(fontsDir).filter((f) => f.endsWith('-OFL.txt')).map((f) => [f, join(fontsDir, f)]),
    ['ui-sdk-LICENSE.txt', join(dirname(webCssPath()), '..', 'LICENSE')],
    ['barkui-LICENSE.txt', join(repoRoot, 'LICENSE')],
  ]
  const files = new Map([
    ['CHANGELOG.md', readFileSync(join(root, 'docs', 'folder-changelog.md'))],
    ['USING.md', readFileSync(join(root, 'USING.md'))],
    ['barkui.css', Buffer.from(partsSheet(version, parts))],
    [TOOLS_SHEET, Buffer.from(toolsFile(version, parts))],
    ['check.py', readFileSync(join(root, 'build', 'dist-check.py'))],
    ['fonts.css', Buffer.from(`${head(version, 'the faces, from fonts/ beside this file')}\n${fontsCss}`)],
    ...faces.map((f) => [`fonts/${f}`, readFileSync(join(fontsDir, f))]),
    ['glyphs.css', Buffer.from(glyphSheet(version))],
    ['glyphs.mjs', readFileSync(join(root, 'glyphs', 'pixel.mjs'))],
    ...licences.map(([name, path]) => [`licences/${name}`, readFileSync(path)]),
    ['marks/dog-current.svg', readFileSync(join(marksDir, 'mark-current.svg'))],
    ['marks/dog.svg', readFileSync(join(marksDir, 'mark.svg'))],
    ['tokens.css', readFileSync(tokensPath)],
  ])
  const sorted = [...files].sort(([a], [b]) => (a < b ? -1 : 1))
  const manifest = manifestBytes(version, sorted.map(([name, data]) => [name, info(data)]))
  return { version, files: [...sorted, ['manifest.json', manifest]] }
}

const info = (data) => ({ bytes: data.length, sha256: createHash('sha256').update(data).digest('hex') })
function manifestBytes(version, records, load = LOAD_ORDER) {
  const manifest = { name: '@barkpark/barkui', layout: LAYOUT, version, load, files: Object.fromEntries(records) }
  return Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`)
}

function refuse(path, why) {
  throw new Error(`${path}: ${why}. Use --out with an empty folder in a new parent directory`)
}

const entry = (path) => lstatSync(path, { throwIfNoEntry: false })
const regular = (stat) => stat?.isFile() && stat.nlink === 1

// The first v1 lacked the tools sheet. Faces and their licences vary within v1.
const variableAsset = (name) => /^(fonts\/[^/\\:]+|licences\/[^/\\:]*-OFL\.txt)$/.test(name) && !name.split('/').includes('..')
const contents = (dir) => readdirSync(dir, { withFileTypes: true }).filter((e) => e.name !== '.DS_Store' || !e.isFile())

// The manifest can identify entries, but only the directory walk supplies paths to read or remove.
function formerFiles(out, files) {
  const dir = entry(out)
  if (!dir) return []
  if (!dir.isDirectory()) refuse(out, 'expected a directory without links')
  const top = contents(out)
  if (!top.length) return []
  const path = join(out, 'manifest.json')
  const marker = entry(path)
  if (!marker) refuse(path, 'no manifest.json')
  if (!regular(marker)) refuse(path, 'expected a regular file without links')
  const raw = readFileSync(path)
  let old
  try { old = JSON.parse(raw.toString('utf8')) } catch { refuse(path, 'invalid JSON') }
  if (old?.name !== '@barkpark/barkui' || old.layout !== LAYOUT || typeof old.version !== 'string' ||
      !old.files || typeof old.files !== 'object' || Array.isArray(old.files) || !Array.isArray(old.load) ||
      !old.load.length || !old.load.every((name) => typeof name === 'string' && name.endsWith('.css') && Object.hasOwn(old.files, name)))
    refuse(path, 'expected a BarkUI v1 manifest')

  const pending = new Set(files.map(([name]) => name).filter((name) => !variableAsset(name)))
  if (!Object.hasOwn(old.files, TOOLS_SHEET)) pending.delete(TOOLS_SHEET)
  for (const name of Object.keys(old.files)) {
    if (variableAsset(name)) pending.add(name)
    else if (!pending.has(name) || name === 'manifest.json') refuse(path, `unexpected file ${name}`)
  }
  const folders = new Set(['fonts', 'licences', 'marks'])
  const checked = new Map()
  function visit(entries, prefix) {
    for (const e of entries) {
      const name = prefix + e.name
      const file = join(out, name)
      if (e.isDirectory() && folders.has(name)) {
        visit(contents(file), name + '/')
        continue
      }
      if (!pending.delete(name) || !regular(entry(file))) refuse(file, 'unexpected file, directory or link')
      if (name === 'manifest.json') continue
      const data = readFileSync(file)
      const actual = info(data)
      const listed = old.files[name]
      if (listed?.bytes !== actual.bytes || listed.sha256 !== actual.sha256) refuse(file, 'missing from manifest or changed')
      if (name === 'barkui.css' && !data.toString().startsWith(head(old.version, 'UI SDK, the base styles and every part')))
        refuse(path, 'version does not match barkui.css')
      checked.set(name, { data, actual })
    }
  }
  visit(top, '')
  if (pending.size) refuse(path, `missing from the former build: ${pending.values().next().value}`)
  const faces = new Set(fontNames(checked.get('fonts.css').data.toString()).map((f) => 'fonts/' + f))
  for (const name of checked.keys())
    if (name.startsWith('fonts/') && !faces.delete(name)) refuse(name, 'not in the former fonts.css')
  if (faces.size) refuse(path, `missing font ${faces.values().next().value}`)
  const sorted = [...checked.keys()].sort()
  const records = sorted.map((name) => [name, checked.get(name).actual])
  if (!raw.equals(manifestBytes(old.version, records, old.load))) refuse(path, 'manifest changed')
  return [...sorted, 'manifest.json']
}

/** Verify the folder and archive before replacing anything. A partial build has no valid completion marker. */
export function buildDist({ out = defaultOut, sha, zip = false, dir } = {}) {
  const { version, files } = distFiles({ sha, dir })
  const target = resolve(out)
  const former = formerFiles(target, files)
  if (zip && /[\\/]/.test(version)) refuse(version, 'use a commit without path separators')
  const archive = zip && zipBytes(files)
  const suffix = zip && version.endsWith('-dirty') ? `-${info(archive).sha256}` : ''
  const zipPath = zip ? join(dirname(target), `barkui-${version}${suffix}.zip`) : null
  if (zipPath === target) refuse(target, 'folder and archive have the same name')
  const existing = zip && entry(zipPath)
  if (existing) {
    // An interrupted publish can leave a second hard link. An identical archive is only ever read.
    if (!existing.isFile()) refuse(zipPath, 'expected a regular archive')
    if (!readFileSync(zipPath).equals(archive)) refuse(zipPath, 'different archive')
  } else if (zip) {
    // Finish writing off the final path. Publish exclusively, even if a file appeared after inspection.
    mkdirSync(dirname(target), { recursive: true })
    const temp = join(dirname(target), `.barkui-${randomUUID()}.tmp`)
    writeFileSync(temp, archive, { flag: 'wx' })
    try { linkSync(temp, zipPath) } finally { unlinkSync(temp) }
  }

  // Remove the marker first and write it last. Never remove a directory or overwrite an unexpected file.
  for (const name of former.reverse()) unlinkSync(join(target, name))
  for (const [path, bytes] of files) {
    const file = join(target, path)
    mkdirSync(dirname(file), { recursive: true })
    writeFileSync(file, bytes, { flag: 'wx' })
  }
  return { version, out, files, zipPath }
}

if (process.argv[1] === import.meta.filename) {
  const arg = (name) => {
    const i = process.argv.indexOf(name)
    return i === -1 ? undefined : process.argv[i + 1]
  }
  try {
    const { version, out, files, zipPath } = buildDist({ out: arg('--out'), sha: arg('--sha'), zip: process.argv.includes('--zip') })
    for (const [path, bytes] of files) console.log(`${String(bytes.length).padStart(8)}  ${path}`)
    console.log(`barkui ${version}: ${files.length} files -> ${out}${zipPath ? `, ${zipPath}` : ''}`)
  } catch (e) {
    console.error(`dist: ${e.message}`)
    process.exit(1)
  }
}
