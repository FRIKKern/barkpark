// BarkUI's faces (fonts/fonts.css) and the tokens that name them (css/base.css): Geist for the interface, Geist
// Mono for code and figures, Source Serif 4 for reading. A part never names a face; it takes one from the sheet.
// UI SDK reaches a face only through --ui-font-sans and --ui-font-mono, which base.css sets in a layer after UI
// SDK's own, so no part falls through to UI SDK's system-font fallback.
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { discoverParts } from '../build/parts.mjs'
import { geistInside } from '../build/pressed-soft.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { readWebCss } from '../sdk/assets.mjs'

const root = join(import.meta.dirname, '..')
const fontsDir = join(root, 'fonts')
const faces = readFileSync(join(fontsDir, 'fonts.css'), 'utf8')
const base = readFileSync(join(root, 'css', 'base.css'), 'utf8')
const uiSdkCss = readWebCss()
/** Each token and the face it must name first. */
const TOKENS = { '--ui-font-sans': 'Geist', '--ui-font-mono': 'Geist Mono', '--bark-font-read': 'Source Serif 4' }
const ALLOWED = ['var(--ui-font-sans)', 'var(--ui-font-mono)', 'var(--bark-font-read)', 'inherit']

const blocks = [...faces.matchAll(/@font-face\s*{([^}]*)}/g)].map((m) => m[1])
const prop = (text, name) => text.match(new RegExp(`(?:^|[;{\\s])${name}\\s*:\\s*([^;}]+)`))?.[1].trim()
const unquote = (s) => s.trim().replace(/^["']|["']$/g, '')
const families = new Set(blocks.map((b) => unquote(prop(b, 'font-family'))))
const decls = (css, name) => [...css.matchAll(new RegExp(`(?:^|[;{\\s])${name}\\s*:\\s*([^;}]+)`, 'g'))].map((m) => m[1].trim())

describe('the faces in fonts/', () => {
  it('every @font-face names a file beside it, and every font file there is named', () => {
    const named = blocks.map((b) => prop(b, 'src').match(/url\(\s*["']?([^"')]+)["']?\s*\)/)[1])
    for (const f of named) expect(existsSync(join(fontsDir, f)), `fonts/${f}`).toBe(true)
    expect(readdirSync(fontsDir).filter((f) => f.endsWith('.woff2')).sort()).toEqual([...new Set(named)].sort())
  })

  it('ships the same unmodified Source Serif 4 files as Studio', () => {
    const studioFontsDir = join(root, '..', '..', '..', 'api', 'priv', 'static', 'fonts')
    for (const style of ['Roman', 'Italic']) {
      const file = `SourceSerif4Variable-${style}.woff2`
      const shipped = readFileSync(join(fontsDir, file))
      expect(shipped.equals(readFileSync(join(studioFontsDir, file))), file).toBe(true)
    }
  })

  it('Geist and Geist Mono keep a 1.15em text box, as tall as a system sans', () => {
    for (const b of blocks.filter((x) => /Geist/.test(prop(x, 'font-family')))) {
      expect(prop(b, 'ascent-override')).toBe('92%')
      expect(prop(b, 'descent-override')).toBe('23%')
      expect(prop(b, 'line-gap-override')).toBe('0%')
    }
  })

  it('every face swaps in and carries its licence beside it', () => {
    for (const b of blocks) expect(prop(b, 'font-display')).toBe('swap')
    const licences = readdirSync(fontsDir).filter((f) => f.endsWith('-OFL.txt'))
    for (const family of families) {
      const own = licences.find((l) => family.replace(/\s+/g, '').startsWith(l.replace('-OFL.txt', '')))
      expect(own, `a licence for ${family}`).toBeTruthy()
      expect(readFileSync(join(fontsDir, own), 'utf8')).toContain('SIL Open Font License, Version 1.1')
    }
  })

  it('base.css names each face first in its token, a fallback after it, in the bark-base layer', () => {
    const layer = base.slice(base.indexOf('@layer bark-base'), base.indexOf('@layer bark-corner'))
    for (const [token, face] of Object.entries(TOKENS)) {
      const value = prop(layer, token)
      expect(value, token).toBeTruthy()
      const list = value.split(',').map(unquote)
      expect(list[0], token).toBe(face)
      expect(families.has(face), `fonts.css declares ${face}`).toBe(true)
      expect(list.length, `${token} falls back after ${face}`).toBeGreaterThan(1)
    }
  })
})

describe('the pictures the pages show', () => {
  it('the pressed soft swatches carry Geist inside their page, and no script that takes a picture names a face of the machine', () => {
    const file = readFileSync(join(fontsDir, 'Geist-var-latin.woff2'))
    const face = geistInside()
    expect(prop(face, 'font-family')).toBe('"Geist"')
    expect(Buffer.from(face.match(/base64,([^"]+)"/)[1], 'base64').equals(file)).toBe(true)
    for (const script of ['pressed-soft.mjs', 'pictures.mjs', 'showroom.css', 'page.mjs']) {
      const text = readFileSync(join(root, 'build', script), 'utf8')
      expect(text, script).not.toMatch(/system-ui|sans-serif|monospace/)
      for (const v of [...decls(text, 'font'), ...decls(text, 'font-family')]) expect(v, `${script} font: ${v}`).toMatch(/var\(--ui-font-(sans|mono)\)$|^14px Geist$|^"?Geist"?$/)
    }
  })
})

describe('every part takes its face from the sheet', () => {
  it('no part.css names a face', () => {
    for (const p of discoverParts(join(root, 'parts'))) {
      for (const v of decls(p.css, 'font-family')) expect(ALLOWED, `parts/${p.name}/part.css font-family: ${v}`).toContain(v)
      expect(decls(p.css, 'font'), `parts/${p.name}/part.css font shorthand`).toEqual([])
    }
  })

  it("UI SDK's sheet reaches a face only through --ui-font-sans and --ui-font-mono", () => {
    for (const v of decls(uiSdkCss, 'font-family')) expect(ALLOWED, `UI SDK font-family: ${v}`).toContain(v)
    for (const v of decls(uiSdkCss, 'font')) expect(v, `UI SDK font: ${v}`).toBe('inherit')
  })

  it('the showroom loads base.css after UI SDK, copies the faces and links them on the page and on the reference page', async () => {
    const at = mkdtempSync(join(tmpdir(), 'barkui-fonts-'))
    try {
      const out = join(at, 'out')
      await buildShowroom({ out, proof: join(at, 'proof.json'), quiet: true })
      const sheet = readFileSync(join(out, 'barkui.css'), 'utf8')
      expect(sheet.indexOf('@layer ui-sdk, bark-base')).toBe(0)
      expect(sheet.indexOf('--ui-font-sans: Geist')).toBeGreaterThan(sheet.indexOf('@layer bark-base {'))
      expect(readFileSync(join(out, 'fonts', 'fonts.css'), 'utf8')).toBe(faces)
      for (const f of readdirSync(fontsDir)) expect(existsSync(join(out, 'fonts', f)), `fonts/${f} in the build`).toBe(true)
      for (const page of ['index.html', 'reference.html'])
        expect(readFileSync(join(out, page), 'utf8'), page).toContain('<link rel="stylesheet" href="fonts/fonts.css">')
    } finally {
      rmSync(at, { recursive: true, force: true })
    }
  })
})
