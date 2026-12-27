// node build/pictures.mjs: retakes every picture the README, QUALITY.md and the
// decisions show, into docs/images/, from the built showroom, and writes their
// stamp (build/picture-stamp.mjs). Run it after `pnpm run build` and
// `pnpm run check`, so the lights in the pictures are the last run's. The
// pictures are the real page; nothing is drawn or hidden for them. Each shows
// one part's section (PICTURED), so a new part leaves them true.
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { chromium } from 'playwright'
import { pressedSoftShot } from './pressed-soft.mjs'
import { pendingPath, PICTURE_PAGES, PICTURED, pictureStamp, stampPath } from './picture-stamp.mjs'
import { buildShowroom, outDir, proofPath, root } from './showroom.mjs'
import { mergeProofs, proofsDir, readProofs, writeProof } from '../check/merge.mjs'
import { assertBrowserAllowed } from '../../../../tooling/chrome/no-browser.mjs'

const images = join(root, 'docs', 'images')
const section = `#part-${PICTURED}`
// The section in a skin and scheme, as the page's address keeps them. `null` is the sheet's first skin.
const SECTIONS = [
  ['showroom-light.png', null, 'light'],
  ['showroom-dark.png', null, 'dark'],
  ['showroom-ember-dark.png', 'ember', 'dark'],
  ['showroom-fjord-light.png', 'fjord', 'light'],
]
const SETTLE_MS = 600 // past the button's 120 ms colour transition after a skin or focus change
const RING = 9 // the focus ring reaches 8px past a control; the next button starts 10px away

const url = (skin, scheme) => `${pathToFileURL(join(outDir, 'index.html'))}#${new URLSearchParams({ ...(skin ? { skin } : {}), scheme })}`

// The lights in the pictures are a run's. A run of one group (check/run.mjs --group k, as the hosted capture checks
// the pictured part's group) leaves its proof in dist/proofs and no dist/proof.json, so the page was built unlit:
// join what the groups proved and build the page again with it.
async function lightThePage() {
  if (existsSync(proofPath)) return
  const { proof, rows } = mergeProofs(readProofs(proofsDir))
  if (!proof) throw new Error(`pictures: no proof lights the page (${rows.join('; ')}); run the check first`)
  writeProof(proofPath, proof)
  await buildShowroom({ proof: proofPath, quiet: true })
}

async function open(browser, skin, scheme) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, colorScheme: scheme, deviceScaleFactor: 2 })
  await page.goto(url(skin, scheme))
  await page.waitForSelector('html[data-ready]')
  // A second guard beside the fast test on the built page: no picture is taken of a page that prints a task id.
  const id = await page.evaluate(() => document.body.innerText.match(/task-[0-9a-f]{6,}/)?.[0])
  if (id) throw new Error(`pictures: the page prints ${id}; the page must say it in plain words (build/page.mjs)`)
  // No picture of a part whose lights are off: the pages show it as the proved look.
  const off = await page.locator(`${section} .sr-light[data-on="false"]`).allInnerTexts()
  if (off.length) throw new Error(`pictures: ${PICTURED} has ${off.length} light(s) off (${off.map((t) => t.replace(/\s+/g, ' ').trim()).join('; ')}); retake after a check that lights it`)
  await page.waitForTimeout(SETTLE_MS)
  return page
}

assertBrowserAllowed()
mkdirSync(images, { recursive: true })
await lightThePage()
const browser = await chromium.launch()
try {
  for (const [file, skin, scheme] of SECTIONS) {
    const page = await open(browser, skin, scheme)
    await page.locator(section).screenshot({ path: join(images, file), scale: 'css' })
    await page.close()
  }
  // The focus ring on the primary and the secondary button, each reached by real Tab presses, side by side.
  for (const scheme of ['light', 'dark']) {
    const page = await open(browser, null, scheme)
    await page.focus(`#part-${PICTURED}-title`)
    const crops = []
    for (const id of ['#button-primary', '#button-secondary']) {
      await page.keyboard.press('Tab')
      await page.waitForTimeout(SETTLE_MS)
      const box = await page.locator(id).boundingBox()
      const clip = { x: box.x - RING, y: box.y - RING, width: box.width + 2 * RING, height: box.height + 2 * RING }
      crops.push((await page.screenshot({ clip })).toString('base64'))
    }
    const sheet = await browser.newPage({ deviceScaleFactor: 1 })
    await sheet.setContent(`<body style="margin:0;display:inline-flex;gap:8px;background:${scheme === 'dark' ? '#000' : '#fff'}">${crops.map((c) => `<img src="data:image/png;base64,${c}">`).join('')}</body>`)
    writeFileSync(join(images, `focus-${scheme}.png`), await sheet.locator('body').screenshot())
    await sheet.close()
    await page.close()
  }
  // The section's head: the part's name and its lights, as the last run left them.
  const page = await open(browser, null, 'light')
  await page.locator(`${section} .sr-part-head`).screenshot({ path: join(images, 'lights-light.png'), scale: 'css' })
  await page.close()
  // The pressed soft swatches the README links to, from the same built sheet.
  await pressedSoftShot(browser, images)
} finally {
  await browser.close()
}
writeFileSync(stampPath, `${pictureStamp()}\n`)
// The retake is done: the pending file goes, and so does each page's note that the retake is pending.
rmSync(pendingPath, { force: true })
for (const page of PICTURE_PAGES) {
  const path = join(root, page), text = readFileSync(path, 'utf8')
  writeFileSync(path, text.replace(/\n<sub>[^\n]*pending a retake \(task-[0-9a-f]{16}\)\.<\/sub>\n/g, ''))
}
console.log(`pictures: ${SECTIONS.length + 3} written to ${images}, stamp ${pictureStamp()}`)
// Throwaway branch, never merged: the pictures of the two looks and the run by keys go out with this run's upload.
const { execFileSync, spawnSync } = await import('node:child_process')
execFileSync(process.execPath, [join(root, 'build', 'look-shots.mjs'), join(images, 'look')], { stdio: 'inherit', env: { ...process.env, LOOK_SHOTS_CHANNEL: 'chrome' } })
const keys = spawnSync(process.execPath, [join(root, 'build', 'look-keys.mjs'), join(images, 'look-keys')], { stdio: 'inherit', timeout: 210_000, env: { ...process.env, LOOK_SHOTS_CHANNEL: 'chrome' } })
// Its exit code is kept beside the pictures: a red case must not stop the upload that shows it.
writeFileSync(join(images, 'look-keys-exit.txt'), `status ${keys.status} signal ${keys.signal}\n`)
console.log(`look-keys: status ${keys.status} signal ${keys.signal}`)
