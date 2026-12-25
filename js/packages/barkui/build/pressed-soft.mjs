// The pressed soft swatches (docs/images/pressed-soft.png): every soft tone's pressed fill with its text,
// in every skin, scheme and surface, read from the built sheet (dist/showroom/tokens.css). build/pictures.mjs
// takes it with the other pictures the pages show, and `pnpm run shots <dir> --pressed-soft` takes it alone.
// The caller launches the browser, so this file never loads the browser library itself.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { SURFACES } from './page.mjs'
import { fontsDir, outDir, skinNames } from './showroom.mjs'

const schemes = ['light', 'dark']

/** Geist's own @font-face with the file inside it: a page made from a string can't reach a file beside it. So the
    picture has BarkUI's letters, whichever machine takes it. */
export function geistInside() {
  const face = readFileSync(join(fontsDir, 'fonts.css'), 'utf8').match(/@font-face\s*{[^}]*font-family: "Geist";[^}]*}/)[0]
  return face.replace(/url\("([^"]+)"\)/, (_, file) => `url("data:font/woff2;base64,${readFileSync(join(fontsDir, file), 'base64')}")`)
}

export async function pressedSoftShot(browser, dir) {
  const tokens = readFileSync(join(outDir, 'tokens.css'), 'utf8')
  const skins = skinNames(tokens)
  const tones = [...new Set([...tokens.matchAll(/--bark-base-([\w-]+)-soft-pressed:/g)].map((m) => m[1]))]
  const rows = SURFACES.map((surface) => `
    <div class="row" data-surface="${surface}">
      <span>${surface}</span>
      ${tones.map((tone) => `<span class="swatch" style="background-color:var(--bark-${tone}-soft-pressed);color:var(--bark-${tone}-text)">${tone}</span>`).join('')}
    </div>`).join('')
  const columns = schemes.map((scheme) => `
    <section data-color-scheme="${scheme}">
      <h2>${scheme}</h2>
      ${skins.map((skin) => `<section class="skin" data-skin="${skin}"><h3>${skin}</h3>${rows}</section>`).join('')}
    </section>`).join('')
  const page = await browser.newPage({ viewport: { width: 980, height: 1120 }, deviceScaleFactor: 1 })
  await page.setContent(`<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Pressed soft fills</title><style>
    ${geistInside()}
    ${tokens}
    body { margin:0; padding:20px; display:inline-block; color:#202529; background:#e9eced; font:14px Geist }
    main { width:920px; display:grid; grid-template-columns:1fr 1fr; gap:12px }
    h1 { margin:0 0 12px; font-size:24px }
    h2, h3, .row { text-transform:capitalize }
    h2 { margin:0 0 6px; font-size:17px }
    h3 { margin:0 0 4px; font-size:14px }
    .skin { margin-bottom:6px; padding:8px; border-radius:8px }
    .row { display:grid; grid-template-columns:60px repeat(${tones.length}, 1fr); align-items:center; gap:5px; padding:4px 6px; border-radius:4px; font-size:12px }
    .swatch { padding:5px; text-align:center; border-radius:3px }
    </style></head><body><h1>Pressed soft fills</h1><main>${columns}</main></body></html>`)
  if (!(await page.evaluate(() => document.fonts.ready.then(() => document.fonts.size === 1 && [...document.fonts].every((f) => f.status === 'loaded'))))) throw new Error('pressed-soft: Geist did not load, so the picture would have the machine\'s letters')
  await page.locator('body').screenshot({ path: join(dir, 'pressed-soft.png') })
  await page.close()
}
