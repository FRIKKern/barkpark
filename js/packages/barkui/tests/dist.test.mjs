// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// The folder an app with no build step serves (build/dist.mjs): the same bytes from the same sources, a manifest
// that holds, a check that fails on copies, and a plain page that gets its skin, faces, glyphs and parts from the
// folder alone.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { JSDOM } from 'jsdom'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { LOAD_ORDER, UI_ICON_ALIASES, buildDist, glyphName } from '../build/dist.mjs'
import { discoverParts } from '../build/parts.mjs'
import { cascade, lightDark, readSheet, splitTop } from './dist-cascade.mjs'

const SHA = '0123456789'
const scratch = mkdtempSync(join(tmpdir(), 'barkui-dist-'))
const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))
const tokens = readFileSync(new URL('../../../../api/priv/barkui/tokens.css', import.meta.url), 'utf8')
const fixture = readFileSync(new URL('./fixtures/static-page.html', import.meta.url), 'utf8')
let first
let second

beforeAll(() => {
  first = buildDist({ out: join(scratch, 'a', 'v1'), sha: SHA, zip: true })
  second = buildDist({ out: join(scratch, 'b', 'v1'), sha: SHA, zip: true })
})
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const filesOf = (dir, below = '') =>
  readdirSync(join(dir, below), { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? filesOf(dir, join(below, e.name)) : [join(below, e.name)],
  ).sort()
const manifestOf = (build) => JSON.parse(readFileSync(join(build.out, 'manifest.json'), 'utf8'))
const python = (args, options = {}) => spawnSync('python3', ['-I', ...args], { encoding: 'utf8', ...options })

describe('the build', () => {
  it('writes the same bytes, zip included, from the same sources and commit', () => {
    expect(filesOf(first.out)).toEqual(filesOf(second.out))
    for (const path of filesOf(first.out)) {
      expect(readFileSync(join(second.out, path)).equals(readFileSync(join(first.out, path))), path).toBe(true)
    }
    expect(readFileSync(second.zipPath).equals(readFileSync(first.zipPath))).toBe(true)
  })

  it('names the version from the package and the commit, and a new commit makes a new version', () => {
    expect(first.version).toBe(`${pkg.version}-${SHA}`)
    expect(manifestOf(first).version).toBe(first.version)
    expect(first.zipPath.endsWith(`barkui-${first.version}.zip`)).toBe(true)
    const other = buildDist({ out: join(scratch, 'c', 'v1'), sha: 'abcdef0123' })
    expect(other.version).toBe(`${pkg.version}-abcdef0123`)
    expect(readFileSync(join(other.out, 'barkui.css'), 'utf8')).toContain(`BarkUI ${other.version}: `)
  })

  it('lists every file it wrote with its size and sha256, and nothing else', () => {
    const { files } = manifestOf(first)
    expect(Object.keys(files)).toEqual(filesOf(first.out).filter((f) => f !== 'manifest.json'))
    for (const [path, { bytes, sha256 }] of Object.entries(files)) {
      const data = readFileSync(join(first.out, path))
      expect(data.length, path).toBe(bytes)
      expect(createHash('sha256').update(data).digest('hex'), path).toBe(sha256)
    }
    const want = ['CHANGELOG.md', 'USING.md', 'check.py', 'glyphs.mjs', 'marks/dog.svg', 'marks/dog-current.svg', 'licences/Geist-OFL.txt', 'licences/ui-sdk-LICENSE.txt']
    for (const path of [...LOAD_ORDER, ...want]) expect(files, path).toHaveProperty([path])
    expect(manifestOf(first)).toMatchObject({ layout: 'v1', load: LOAD_ORDER })
  })

  it('ships the sheet of skins as Barkpark holds it, and the parts without the showroom pins', () => {
    expect(readFileSync(join(first.out, 'tokens.css'), 'utf8')).toBe(tokens)
    const parts = readFileSync(join(first.out, 'barkui.css'), 'utf8')
    expect(parts).toContain('@layer bark-parts {')
    expect(parts).not.toMatch(/data-pin/)
  })

  it('refuses to empty a folder it did not write', () => {
    const busy = join(scratch, 'busy')
    mkdirSync(busy, { recursive: true })
    writeFileSync(join(busy, 'notes.txt'), 'keep me')
    expect(() => buildDist({ out: busy, sha: SHA })).toThrow(/no manifest\.json/)
    expect(readFileSync(join(busy, 'notes.txt'), 'utf8')).toBe('keep me')
  })
})

describe('check.py, run from the unzipped release', () => {
  const unzipped = join(scratch, 'unzipped')
  const app = join(scratch, 'app')
  beforeAll(() => {
    const unzip = python(['-c', 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])', first.zipPath, unzipped])
    expect(unzip.stderr).toBe('')
    mkdirSync(app, { recursive: true })
  })

  it('passes the folder as built and an app that only reads BarkUI', () => {
    writeFileSync(join(app, 'app.css'), '.card { color: var(--ui-foreground); --app-gap: 8px; }\n')
    const run = python([join(unzipped, 'check.py'), '--app', app])
    expect(run.stderr).toBe('')
    expect(run.status).toBe(0)
    expect(run.stdout).toContain(`barkui ${first.version}: `)
  })

  it('passes an app that holds the folder, named by a relative path as USING.md writes it', () => {
    const site = join(scratch, 'site')
    python(['-c', 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])', first.zipPath, join(site, 'static', 'barkui')])
    writeFileSync(join(site, 'static', 'app.css'), '.card { color: var(--ui-foreground); }\n')
    const run = python([join('static', 'barkui', 'check.py'), '--app', 'static'], { cwd: site })
    expect(run.stderr).toBe('')
    expect(run.status).toBe(0)
    expect(run.stdout).toContain('app: 1 files')
  })

  it('fails on an edited or an extra file in the folder', () => {
    const copy = join(scratch, 'edited')
    python(['-c', 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])', first.zipPath, copy])
    writeFileSync(join(copy, 'barkui.css'), `${readFileSync(join(copy, 'barkui.css'), 'utf8')}\n.x{}\n`)
    writeFileSync(join(copy, 'mine.css'), '')
    const run = python([join(copy, 'check.py')])
    expect(run.status).toBe(1)
    expect(run.stderr).toContain('barkui.css: changed since BarkUI built it')
    expect(run.stderr).toContain('mine.css: not part of BarkUI')
  })

  it('fails when the app sets a BarkUI name, declares a face or keeps a copy', () => {
    writeFileSync(join(app, 'own.css'), ':root {\n  --bark-base-background: #fff;\n}\n@font-face { font-family: "Geist"; src: url(g.woff2); }\n')
    writeFileSync(join(app, 'dog.svg'), readFileSync(join(unzipped, 'marks', 'dog.svg')))
    writeFileSync(join(app, 'tokens.css'), '/* an old copy */\n')
    const run = python([join(unzipped, 'check.py'), '--app', app])
    expect(run.status).toBe(1)
    expect(run.stderr).toMatch(/own\.css:2: sets a BarkUI name/)
    expect(run.stderr).toMatch(/own\.css:4: declares BarkUI's face Geist/)
    expect(run.stderr).toMatch(/dog\.svg: a copy of BarkUI's marks\/dog\.svg/)
    expect(run.stderr).toMatch(/tokens\.css: an own copy of BarkUI's tokens\.css/)
  })
})

describe('a plain page that loads only the folder', () => {
  let doc
  let look
  let sheet
  const skin = (name) => {
    const [, block] = tokens.match(new RegExp(`\\[data-skin="${name}"\\][^{]*\\{([^}]+)\\}`))
    return (token) => block.match(new RegExp(`${token}: ([^;]+);`))[1]
  }
  beforeAll(() => {
    sheet = readSheet(LOAD_ORDER.map((f) => readFileSync(join(first.out, f), 'utf8')).join('\n'))
    doc = new JSDOM(fixture).window.document
    look = cascade(sheet)
  })
  const byId = (id) => doc.getElementById(id)

  it('asks for no file the folder lacks', () => {
    const { files } = manifestOf(first)
    const asked = [...fixture.matchAll(/\s(?:href|src)="([^"#]+)/g)].map((m) => m[1])
    const fromSheet = LOAD_ORDER.flatMap((f) => [...readFileSync(join(first.out, f), 'utf8').matchAll(/url\("(?!data:)([^"]+)"\)/g)].map((m) => m[1]))
    expect(asked).toEqual([...LOAD_ORDER, 'marks/dog.svg'])
    expect(fromSheet.length).toBeGreaterThan(0)
    for (const path of [...asked, ...fromSheet]) expect(files, path).toHaveProperty([path])
  })

  it('declares the three faces from the folder and sets the page in Geist', () => {
    expect(sheet.faces.map((f) => f['font-family'].replaceAll('"', ''))).toEqual(
      expect.arrayContaining(['Geist', 'Geist Mono', 'Source Serif 4']),
    )
    expect(look.value(doc.body, 'font-family')).toMatch(/^Geist,/)
  })

  it('gives every pixel glyph a mask, the same one glyphs.mjs draws, and keeps the UI SDK icon names as aliases', async () => {
    const glyphs = await import(pathToFileURL(join(first.out, 'glyphs.mjs')).href)
    const marks = Object.keys(glyphs.MARKS)
    expect(marks.length).toBeGreaterThan(0)
    for (const name of marks) expect(look.value(doc.body, `--bark-glyph-${glyphName(name)}`), name).toBe(glyphs.maskUri(name))
    for (const [icon, name] of Object.entries(UI_ICON_ALIASES)) {
      expect(look.value(byId('solid'), `--ui-icon-${icon}`), icon).toBe(glyphs.maskUri(name))
    }
    for (const digit of '0123456789') expect(look.value(doc.body, `--bark-glyph-num-${digit}`)).toMatch(/^url\("data:image\/svg\+xml,/)
    expect(glyphs.mark('check')).toMatch(/^<svg [^>]*aria-hidden="true"/)
    expect(glyphs.numerals('42')).toMatch(/<span class="sr" style="[^"]+">42<\/span>/)
    expect(readFileSync(join(first.out, 'marks', 'dog-current.svg'), 'utf8')).toMatch(/^<svg [^>]*>.*fill="currentColor"/s)
  })

  it('pixel numerals clip only the text and leave one value for a screen reader', async () => {
    expect.assertions(18)
    const { numerals } = await import(pathToFileURL(join(first.out, 'glyphs.mjs')).href)
    for (const css of ['', '.sr { display: none; visibility: hidden }']) {
      const { document, getComputedStyle } = new JSDOM(`<style>${css}</style>${numerals('1,234.5%')}`).window
      const number = document.querySelector('.px-num')
      expect(number.textContent).toBe('1,234.5%')
      expect(number.querySelectorAll('svg')).toHaveLength(1)
      expect(number.querySelectorAll('svg[aria-hidden="true"] path')).toHaveLength(8)
      const text = number.querySelector('span.sr')
      expect(text.textContent).toBe('1,234.5%')
      expect(text.closest('[hidden], [aria-hidden="true"]')).toBeNull()
      const style = getComputedStyle(text)
      expect([style.position, style.width, style.height, style.overflow, style.clipPath]).toEqual(['absolute', '1px', '1px', 'hidden', 'inset(50%)'])
      expect(style.display).not.toBe('none')
      expect(style.visibility).toBe('visible')
      number.parentElement.style.visibility = 'hidden'
      expect(getComputedStyle(text).visibility).toBe('hidden')
    }
  })

  it('paints the skin on <html>, a raised surface, and a nested dark skin', () => {
    const fjord = skin('fjord')
    const ember = skin('ember')
    expect(look.colour(doc.body, 'background')).toBe(lightDark(fjord('--bark-base-background'), false))
    expect(look.colour(byId('raised'), 'background-color')).toBe(lightDark(fjord('--bark-raised-background'), false))
    expect(look.colour(byId('solid'), 'background')).toBe(lightDark(fjord('--bark-raised-primary'), false))
    expect(look.colour(byId('solid'), 'color')).toBe(lightDark(fjord('--bark-raised-primary-foreground'), false))
    expect(look.value(byId('ember'), 'color-scheme')).toBe('dark')
    expect(look.colour(byId('ember-solid'), 'background')).toBe(lightDark(ember('--bark-base-primary'), true))
    expect(look.colour(byId('ember-solid'), 'background')).not.toBe(look.colour(byId('solid'), 'background'))
  })

  it('switches the corner with data-corner', () => {
    expect(look.value(byId('solid'), '--bark-corner')).toBe('4px')
    expect(look.value(byId('square-button'), '--bark-corner')).toBe('0px')
  })

  // A list or a group box that no sheet styles is only structure, so the check asks about the slots each part's own
  // part.css draws: the folder's sheet must reach each of them in that part's example markup.
  it("styles every slot each part draws, on that part's example, from the folder's sheet", () => {
    const bySlot = new Map()
    for (const rule of sheet.rules) {
      for (const [, slot] of rule.selector.matchAll(/data-slot="([\w-]+)"/g)) bySlot.set(slot, [...(bySlot.get(slot) ?? []), rule])
    }
    const reaches = (el, slot) =>
      (bySlot.get(slot) ?? []).some((rule) =>
        splitTop(rule.selector).some((s) => {
          try {
            return el.matches(s)
          } catch {
            return false
          }
        }),
      )
    const parts = discoverParts()
    expect(parts.length).toBeGreaterThan(0)
    for (const part of parts) {
      const page = new JSDOM(`<!doctype html><html><body>${part.example}</body></html>`).window.document
      const drawn = new Set([...part.css.matchAll(/data-slot="([\w-]+)"/g)].map((m) => m[1]))
      const slots = [...drawn].filter((slot) => page.querySelector(`[data-slot="${slot}"]`))
      expect(slots.length, `parts/${part.name} draws no slot its example uses`).toBeGreaterThan(0)
      for (const slot of slots) {
        const styled = [...page.querySelectorAll(`[data-slot="${slot}"]`)].some((el) => reaches(el, slot))
        expect(styled, `parts/${part.name}: data-slot="${slot}"`).toBe(true)
      }
    }
  })

  it('names every skin of the sheet on the usage page', () => {
    const using = readFileSync(join(first.out, 'USING.md'), 'utf8')
    const skins = [...new Set([...tokens.matchAll(/\[data-skin="([\w-]+)"\]/g)].map((m) => m[1]))]
    expect(skins.length).toBeGreaterThan(0)
    for (const name of skins) expect(using).toContain(`\`${name}\``)
  })
})
