// node check/shots.mjs <dir>: light and dark shots of the built showroom, 1440
// wide: the button's stage on every surface, stacked, one picture per scheme
// (surfaces-light.png, surfaces-dark.png). The pictures these pages show (the
// whole page, the focus ring, a light not proved) are taken by build/pictures.mjs.
// Pass <dir> --pressed-soft to picture the pressed soft tokens instead.
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { SURFACES } from '../build/page.mjs'
import { outDir, skinNames } from '../build/showroom.mjs'
import { launch } from './acts.mjs'

const schemes = ['light', 'dark']

async function surfaceShots(browser, dir) {
  for (const scheme of schemes) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, colorScheme: scheme, deviceScaleFactor: 2 })
    await page.goto(`${pathToFileURL(join(outDir, 'index.html'))}#scheme=${scheme}`)
    await page.waitForSelector('html[data-ready]')
    const sheet = await browser.newPage({ deviceScaleFactor: 1, colorScheme: scheme })
    const rows = []
    for (const surface of SURFACES) {
      await page.evaluate((v) => document.querySelector('[data-part="button"]').setAttribute('data-surface', v), surface)
      await page.waitForTimeout(250)
      // The whole stage and a margin round it, so the surface's own edge (the sunken rim) shows on every side.
      const clip = await page.evaluate(() => {
        const stage = document.querySelector('[data-part="button"]').getBoundingClientRect()
        return { x: stage.x + window.scrollX - 8, y: stage.y + window.scrollY - 8, width: stage.width + 16, height: stage.height + 16 }
      })
      rows.push([surface, `data:image/png;base64,${(await page.screenshot({ clip, fullPage: true })).toString('base64')}`])
    }
    const ground = scheme === 'dark' ? '#000' : '#fff'
    const ink = scheme === 'dark' ? '#9a9a9a' : '#5f5f5f'
    await sheet.setContent(`<body style="margin:0;padding:32px;display:inline-flex;flex-direction:column;gap:16px;background:${ground};color:${ink};font:26px system-ui">${rows.map(([n, c]) => `<div>${n}</div><img src="${c}">`).join('')}</body>`)
    await sheet.locator('body').screenshot({ path: join(dir, `surfaces-${scheme}.png`) })
    await page.close()
    await sheet.close()
  }
}

async function pressedSoftShot(browser, dir) {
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
    ${tokens}
    body { margin:0; padding:20px; display:inline-block; color:#202529; background:#e9eced; font:14px system-ui }
    main { width:920px; display:grid; grid-template-columns:1fr 1fr; gap:12px }
    h1 { margin:0 0 12px; font-size:24px }
    h2, h3, .row { text-transform:capitalize }
    h2 { margin:0 0 6px; font-size:17px }
    h3 { margin:0 0 4px; font-size:14px }
    .skin { margin-bottom:6px; padding:8px; border-radius:8px }
    .row { display:grid; grid-template-columns:60px repeat(${tones.length}, 1fr); align-items:center; gap:5px; padding:4px 6px; border-radius:4px; font-size:12px }
    .swatch { padding:5px; text-align:center; border-radius:3px }
    </style></head><body><h1>Pressed soft fills</h1><main>${columns}</main></body></html>`)
  await page.locator('body').screenshot({ path: join(dir, 'pressed-soft.png') })
  await page.close()
}

const [dir, mode] = process.argv.slice(2)
if (!dir || (mode && mode !== '--pressed-soft')) throw new Error('usage: pnpm run shots <dir> [--pressed-soft]')
mkdirSync(dir, { recursive: true })
const browser = await launch()
try {
  await (mode === '--pressed-soft' ? pressedSoftShot : surfaceShots)(browser, dir)
} finally {
  await browser.close()
}
console.log(`shots in ${dir}`)
