// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// The folder an app with no build step serves (build/dist.mjs): the same bytes from the same sources, a manifest
// that holds, a check that fails on copies, and a plain page that gets its skin, faces, glyphs and parts from the
// folder alone.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { cpSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, readlinkSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { JSDOM } from 'jsdom'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { LOAD_ORDER, UI_ICON_ALIASES, buildDist, glyphName } from '../build/dist.mjs'
import { zipBytes } from '../build/zip.mjs'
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

// Save the complete site, including empty directories and links, without following a link.
function snapshot(root, below = '', entries = new Map()) {
  for (const e of readdirSync(join(root, below), { withFileTypes: true })) {
    const name = join(below, e.name)
    const path = join(root, name)
    if (e.isDirectory()) {
      entries.set(name, 'directory')
      snapshot(root, name, entries)
    } else entries.set(name, e.isSymbolicLink() ? 'link: ' + readlinkSync(path) : readFileSync(path))
  }
  return entries
}

describe('replacing a dist', () => {
  const app = Buffer.from([0, 255, 66])
  const sha = 'abcdef0123'
  const archive = `barkui-${pkg.version}-${sha}.zip`
  const link = (path, target) => {
    renameSync(path, target)
    symlinkSync(target, path)
  }

  const record = (data) => ({ bytes: data.length, sha256: createHash('sha256').update(data).digest('hex') })
  function save(out, old) {
    old.files = Object.fromEntries(Object.keys(old.files).sort().map((name) => [name, old.files[name]]))
    writeFileSync(join(out, 'manifest.json'), JSON.stringify(old, null, 2) + '\n')
  }

  it.each(['direct rebuild', 'folder-only build', 'deleted folder', 'clean zip'])('keeps both dirty zips across a %s', (step) => {
    const root = mkdtempSync(join(scratch, 'dirty-'))
    const dir = join(root, 'parts')
    mkdirSync(dir)
    const options = { out: join(root, 'v1'), dir, sha: SHA + '-dirty', zip: true }
    const firstZip = buildDist(options).zipPath
    const before = readFileSync(firstZip)
    const clean = step === 'clean zip' && buildDist({ out: options.out, sha: SHA, zip: true })
    const part = discoverParts()[0]
    cpSync(part.dir, join(dir, part.name), { recursive: true })
    if (step === 'folder-only build') buildDist({ ...options, zip: false })
    if (step === 'deleted folder') rmSync(options.out, { recursive: true })
    const rebuilt = buildDist(options)
    const after = readFileSync(rebuilt.zipPath)
    expect(new Map(rebuilt.files).get('barkui.css').toString()).toContain(`/* parts/${part.name}/part.css */`)
    expect(after.equals(before)).toBe(false)
    expect(after.equals(zipBytes(rebuilt.files))).toBe(true)
    expect(readFileSync(firstZip).equals(before)).toBe(true)
    if (clean) expect(readFileSync(clean.zipPath).equals(zipBytes(clean.files))).toBe(true)
    expect(rebuilt.version).toBe(`${pkg.version}-${SHA}-dirty`)
    expect(rebuilt.zipPath).toBe(join(root, `barkui-${rebuilt.version}-${record(after).sha256}.zip`))
    if (step === 'direct rebuild') expect(buildDist(options).zipPath).toBe(rebuilt.zipPath)
  })

  it('refuses different bytes even when the clean zip matches the former folder', () => {
    const root = mkdtempSync(join(scratch, 'clean-'))
    const options = { out: join(root, 'v1'), sha: SHA, zip: true }
    const { zipPath } = buildDist(options)
    const before = readFileSync(zipPath)
    const dir = join(root, 'parts')
    mkdirSync(dir)
    expect(() => buildDist({ ...options, dir })).toThrow(/different archive/)
    expect(readFileSync(zipPath).equals(before)).toBe(true)
  })

  it.each(['added font', 'removed font', 'renamed font', 'removed licence', 'changed load order'])('rebuilds an intact v1 (%s)', (change) => {
    const root = mkdtempSync(join(scratch, 'former-'))
    const out = join(root, 'v1')
    cpSync(first.out, out, { recursive: true })
    const old = manifestOf({ out })
    if (change === 'changed load order') old.load.reverse()
    else if (change === 'removed licence') {
      old.files['licences/Former-OFL.txt'] = record(app)
      writeFileSync(join(out, 'licences/Former-OFL.txt'), app)
    } else {
      const current = Object.keys(old.files).find((name) => name.startsWith('fonts/'))
      const former = 'fonts/Former.woff2'
      const sheet = join(out, 'fonts.css')
      let css = readFileSync(sheet, 'utf8')
      if (change === 'removed font') {
        css += `\n@font-face { src: url("${former}"); }\n`
        writeFileSync(join(out, former), app)
        old.files[former] = record(app)
      } else {
        const rename = change === 'renamed font'
        css = css.replace(`url("${current}")`, rename ? `url("${former}")` : 'local("Former")')
        if (rename) old.files[former] = old.files[current]
        renameSync(join(out, current), rename ? join(out, former) : join(root, 'aside'))
        delete old.files[current]
      }
      writeFileSync(sheet, css)
      old.files['fonts.css'] = record(Buffer.from(css))
    }
    save(out, old)
    buildDist({ out, sha: SHA })
    expect(filesOf(out)).toEqual(filesOf(first.out))
    for (const [name, bytes] of first.files) expect(readFileSync(join(out, name)).equals(bytes), name).toBe(true)
  })

  it('leaves Finder metadata alone in both empty and built folders', () => {
    const out = mkdtempSync(join(scratch, 'finder-'))
    writeFileSync(join(out, '.DS_Store'), app)
    buildDist({ out, sha: SHA })
    writeFileSync(join(out, 'fonts', '.DS_Store'), app)
    buildDist({ out, sha })
    for (const dir of [out, join(out, 'fonts')]) expect(readFileSync(join(dir, '.DS_Store'))).toEqual(app)
  })

  it.each([
    ['web manifest', 'manifest.json', ({ manifest }) => writeFileSync(manifest, '{"start_url":"/"}')],
    ['app manifest with files', 'manifest.json', ({ manifest }) => writeFileSync(manifest, '{"start_url":"/","files":{}}')],
    ['invalid JSON', 'manifest.json', ({ manifest }) => writeFileSync(manifest, '{')],
    ['edited manifest', 'manifest.json', ({ manifest }) => writeFileSync(manifest, ' ', { flag: 'a' })],
    ['extra file with its real hash', 'mine.txt', ({ out }) => {
      const old = manifestOf({ out })
      old.files['mine.txt'] = record(app)
      writeFileSync(join(out, 'mine.txt'), app)
      save(out, old)
    }],
    ['changed former licence', 'Former-OFL.txt', ({ out }) => {
      const old = manifestOf({ out })
      old.files['licences/Former-OFL.txt'] = record(app)
      writeFileSync(join(out, 'licences/Former-OFL.txt'), Buffer.from([0, 255, 67]))
      save(out, old)
    }],
    ...['relative', 'absolute'].map((kind) => [kind + ' outside path', 'index.html', ({ root, out }) => {
      const old = manifestOf({ out })
      old.files[kind === 'absolute' ? join(root, 'index.html') : '../index.html'] = record(app)
      save(out, old)
    }]),
    ['hidden file', '.mine', ({ out }) => writeFileSync(join(out, '.mine'), app)],
    ['linked metadata', '.DS_Store', ({ root, out }) => symlinkSync(join(root, 'index.html'), join(out, '.DS_Store'))],
    ['empty directory', 'extra', ({ out }) => mkdirSync(join(out, 'marks', 'extra'))],
    ['nested file', 'mine.txt', ({ out }) => writeFileSync(join(out, 'fonts', 'mine.txt'), app)],
    ['interrupted build', 'manifest.json', ({ root, manifest }) => renameSync(manifest, join(root, 'partial'))],
    ['missing file', 'tokens.css', ({ root, file }) => renameSync(file, join(root, 'missing'))],
    ['same-size edit', 'tokens.css', ({ file }) => {
      const bytes = readFileSync(file)
      expect(bytes.length).toBeGreaterThan(0)
      bytes[0] ^= 1
      writeFileSync(file, bytes)
    }],
    ['hard link', 'tokens.css', ({ root, file }) => linkSync(file, join(root, 'copy'))],
    ['linked file', 'tokens.css', ({ root, file }) => link(file, join(root, 'sheet'))],
    ['linked directory', 'marks', ({ root, out }) => link(join(out, 'marks'), join(root, 'original'))],
    ['linked manifest', 'manifest.json', ({ root, manifest }) => link(manifest, join(root, 'original'))],
    ['linked output', 'v1', ({ root, out }) => link(out, join(root, 'original'))],
    ['zip collision', archive, ({ root }) => writeFileSync(join(root, archive), app)],
    ['app zip containing a different version', archive, ({ root }) => cpSync(first.zipPath, join(root, archive))],
    ['edited zip', archive, ({ root, out }) => {
      const { zipPath } = buildDist({ out, sha, zip: true })
      const bytes = readFileSync(zipPath)
      bytes[0] ^= 1
      writeFileSync(join(root, archive), bytes)
    }],
    ['linked zip', archive, ({ root }) => symlinkSync(join(root, 'index.html'), join(root, archive))],
  ])('keeps every byte for %s', (what, blocker, plant) => {
    const root = mkdtempSync(join(scratch, 'site-'))
    const out = join(root, 'v1')
    writeFileSync(join(root, 'index.html'), app)
    if (what === 'web manifest') {
      mkdirSync(out)
      writeFileSync(join(out, 'index.html'), app)
    } else cpSync(first.out, out, { recursive: true })
    plant({ root, out, manifest: join(out, 'manifest.json'), file: join(out, 'tokens.css') })
    const before = snapshot(root)
    let error
    try { buildDist({ out, sha, zip: what !== 'web manifest' }) } catch (e) { error = e }
    const after = snapshot(root)
    expect(before.size).toBeGreaterThan(1)
    for (const [name, bytes] of before) {
      const got = after.get(name)
      expect(Buffer.isBuffer(bytes) ? Buffer.isBuffer(got) && bytes.equals(got) : bytes === got, name).toBe(true)
    }
    expect([...after.keys()].sort()).toEqual([...before.keys()].sort())
    expect(error?.message).toContain(blocker)
    expect(error.message).toContain('--out')
    if (what === 'changed former licence') expect(error.message).toContain('changed')
  })

  it('accepts an empty folder, an intact v1 before the tools sheet and an identical zip', () => {
    const root = mkdtempSync(join(scratch, 'older-'))
    const out = join(root, 'v1')
    mkdirSync(out)
    const old = manifestOf(buildDist({ out, sha: SHA }))
    expect(old.files['barkui-tools.css']).toBeDefined()
    delete old.files['barkui-tools.css']
    renameSync(join(out, 'barkui-tools.css'), join(root, 'aside'))
    writeFileSync(join(out, 'manifest.json'), JSON.stringify(old, null, 2) + '\n')
    const options = { out, sha, zip: true }
    const rebuilt = buildDist(options)
    expect(manifestOf(rebuilt).files['barkui-tools.css']).toBeDefined()
    expect(manifestOf(rebuilt).version).toBe(`${pkg.version}-${sha}`)
    const zip = readFileSync(rebuilt.zipPath)
    expect(readFileSync(buildDist(options).zipPath).equals(zip)).toBe(true)
    const temp = join(root, '.barkui-interrupted.tmp')
    linkSync(rebuilt.zipPath, temp)
    expect(buildDist(options).zipPath).toBe(rebuilt.zipPath)
    expect(readFileSync(temp).equals(zip)).toBe(true)
  })
})

it('every live invalid field in the examples has its name and error once without script', () => {
  const parts = discoverParts(process.env.BARKUI_SOURCE_PARTS)
  const doc = new JSDOM(parts.map((part) => part.example).join('\n')).window.document
  const controls = [...doc.querySelectorAll('[aria-invalid="true"]')].filter((el) => !el.closest('[inert]'))
  expect(controls.length).toBeGreaterThan(0)
  for (const el of controls) {
    const field = el.closest('[data-slot="field"]')
    expect(field, el.outerHTML).toBeTruthy()
    const label = field.querySelector('[data-slot="field-label"]')
    const error = field.querySelector('[data-slot="field-error"]')
    if (!label && el.matches('[role="checkbox"]')) expect(el.textContent.trim()).not.toBe('')
    else {
      expect(label?.id, el.id).toBeTruthy()
      expect(label.textContent.trim(), el.id).not.toBe('')
      expect.soft(el.getAttribute('aria-labelledby'), el.id).toBe(label.id)
    }
    expect(error?.id, el.id).toBeTruthy()
    expect(error.textContent.trim(), el.id).not.toBe('')
    expect.soft(el.getAttribute('aria-describedby'), el.id).toBe(error.id)
  }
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
    expect(glyphs.numerals('42')).toContain('<span class="sr">42</span>')
    expect(readFileSync(join(first.out, 'marks', 'dog-current.svg'), 'utf8')).toMatch(/^<svg [^>]*>.*fill="currentColor"/s)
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
