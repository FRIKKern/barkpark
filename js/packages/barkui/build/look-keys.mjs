// node build/look-keys.mjs <output directory>
import { mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { build } from 'esbuild'
import { chromium } from 'playwright'
import { assertBrowserAllowed } from '../../../../tooling/chrome/no-browser.mjs'
import { registrationCalls } from '../sdk/registrations.mjs'
import { buildDist } from './dist.mjs'
import { discoverParts } from './parts.mjs'

if (process.argv.length !== 3) throw Error('usage: node build/look-keys.mjs <output directory>')
assertBrowserAllowed()
const out = resolve(process.argv[2])
const root = join(import.meta.dirname, '..')
const results = []
mkdirSync(out, { recursive: true })
const save = () => writeFileSync(join(out, 'result.json'), JSON.stringify(results, null, 2))
save()

// Keys to the subject, then a key to leave it if it only exists while the popup is open.
const tab = ['Tab'], file = [...tab, 'Enter'], share = [...file, 'End']
const cases = [
  ['button', 'button', 'button-primary', tab],
  ['choice', 'segmented-control', 'segmented-control-day', tab],
  ['field', 'text-field', 'text-field-title', tab],
  ['wrong-unfocused', 'text-field', 'text-field-id', Array(4).fill('Tab')],
  ['wrong-focused', 'text-field', 'text-field-email', Array(5).fill('Tab')],
  ['menu', 'menu', 'menu-page-trigger', tab],
  ['menu-open', 'menu', 'menu-page-rename', file, 'ArrowDown', 'menu-page-content'],
  ['menubar', 'menubar', 'menubar-file-trigger', tab],
  ['file-open', 'menubar', 'menubar-file-new', file, 'ArrowDown', 'menubar-file-content'],
  ['submenu-trigger', 'menubar', 'share', share, null, 'menubar-file-content'],
  ['submenu-open', 'menubar', 'send', [...share, 'ArrowRight'], 'ArrowDown', 'sharing'],
  ['popover', 'popover', 'popover-link-trigger', tab],
  ['popover-open', 'popover', 'popover-link-address', file, 'Tab', 'popover-link-content'],
  ['popover-closed', 'popover', 'popover-link-trigger', [...file, 'Escape']],
  ['toolbar', 'toolbar', 'toolbar-bold', tab],
]
const parts = discoverParts().filter(p => cases.some(c => c[1] === p.name))
buildDist({ out: join(out, 'barkui') })
await build({
  stdin: { contents: registrationCalls(parts).join('\n'), resolveDir: root },
  bundle: true, format: 'iife', define: { 'process.env.NODE_ENV': '"production"' }, outfile: join(out, 'keys.js'),
})
// File has New and Export. Add the SDK submenu before the elements upgrade.
const sub = `<ui-menu-sub><ui-menu-sub-trigger id="share" data-slot="menu-trigger">Share</ui-menu-sub-trigger>
  <ui-menu-sub-content id="sharing" data-slot="menu-content">
    <ui-menu-item id="send" value="send" data-slot="menu-item">Send</ui-menu-item>
    <ui-menu-item value="copy" data-slot="menu-item">Copy</ui-menu-item>
  </ui-menu-sub-content></ui-menu-sub>`
for (const p of parts) {
  const body = p.name === 'menubar' ? p.example.replace('</ui-menu-content>', sub + '</ui-menu-content>') : p.example
  writeFileSync(join(out, p.name + '.html'), `<!doctype html><html><head>
    <link rel="stylesheet" href="barkui/tokens.css"><link rel="stylesheet" href="barkui/fonts.css">
    <link rel="stylesheet" href="barkui/barkui.css"><style>
    body{padding:64px} [data-demo-row]{display:flex;gap:16px;flex-wrap:wrap;margin:20px}
    [data-demo-row][inert]{display:none}</style>
    <script>const [look,scheme]=location.hash.slice(1).split('-')
    Object.assign(document.documentElement.dataset,{look,colorScheme:scheme})</script>
    <script defer src="keys.js"></script></head><body>${body}</body></html>`)
}

async function capture(page, id) {
  await page.waitForTimeout(320)
  const state = await page.evaluate(id => {
    const el = document.getElementById(id), active = document.activeElement
    const words = {}, walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
    let n = 0
    for (let node; (node = walk.nextNode()); n++) {
      for (const m of node.data.matchAll(/\S+/g)) {
        const range = new Range()
        range.setStart(node, m.index)
        range.setEnd(node, m.index + m[0].length)
        const r = range.getBoundingClientRect()
        if (r.width) words[n + ':' + m.index + ':' + m[0]] = [r.x, r.y]
      }
    }
    for (const input of document.querySelectorAll('input[id]')) {
      const r = input.getBoundingClientRect(), s = getComputedStyle(input)
      const pad = side => parseFloat(s['border' + side + 'Width']) + parseFloat(s['padding' + side])
      if (r.width) words[input.id] = [r.left + pad('Left') - input.scrollLeft, (r.top + pad('Top') + r.bottom - pad('Bottom')) / 2]
    }
    const wrong = document.getElementById('text-field-email')
    return { focus: active.id || active.localName, visible: el === active && el.matches(':focus-visible'),
      rect: el.getBoundingClientRect().toJSON(), words, wrong: wrong?.hasAttribute('data-invalid') && !!wrong.offsetWidth,
      wrongRect: wrong?.getBoundingClientRect().toJSON(),
      open: [...document.querySelectorAll(':popover-open')].map(e => e.id),
      forced: matchMedia('(forced-colors: active)').matches, scheme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light' }
  }, id)
  return { ...state, png: await page.screenshot({ caret: 'hide', scale: 'css' }) }
}

// Require a changed stripe against the adjacent fill on at least two sides. A uniform highlight is insufficient.
async function pixels({ images, rect }) {
  const [on, off] = await Promise.all(images.map(async src => {
    const image = new Image()
    image.src = 'data:image/png;base64,' + src
    await image.decode()
    const c = document.createElement('canvas')
    c.width = image.width
    c.height = image.height
    const ctx = c.getContext('2d')
    ctx.drawImage(image, 0, 0)
    const data = ctx.getImageData(0, 0, c.width, c.height).data
    return (x, y) => data.subarray(4 * (y * c.width + x), 4 * (y * c.width + x) + 3)
  }))
  const delta = (a, b) => Math.max(...[0, 1, 2].map(i => Math.abs(a[i] - b[i])))
  return ['top', 'bottom', 'left', 'right'].map((side, i) => {
    const length = Math.floor(i < 2 ? rect.width : rect.height)
    let count = 0, best = 0
    for (let depth = -5; depth <= 5; depth++) {
      let hits = 0
      for (let t = Math.ceil(length / 4); t < 3 * length / 4; t++) {
        const point = d => [Math.floor(i < 2 ? rect.x + t : rect[side] + (i === 2 ? d : -d - 1)),
          Math.floor(i >= 2 ? rect.y + t : rect[side] + (i === 0 ? d : -d - 1))]
        const p = point(depth), q = point(depth + 2)
        if (delta(on(...p), off(...p)) >= 32 && delta(on(...p), on(...q)) >= 32) hits++
      }
      count += hits
      best = Math.max(best, hits)
    }
    return { side, count, stripe: best >= Math.max(3, length / 5) }
  })
}

const browser = await chromium.launch({ chromiumSandbox: true, channel: process.env.LOOK_SHOTS_CHANNEL || undefined })
try {
  for (const look of ['retro', 'clean']) for (const scheme of ['light', 'dark']) for (const forced of [false, true]) {
    for (const [name, part, id, keys, away, popup] of look === 'clean' ? cases.slice(0, 1) : cases) {
      const label = [look, scheme, forced ? 'forced' : 'normal', name].join('-')
      const result = { label, keys, expected: id, ok: false }
      results.push(result)
      const page = await browser.newPage({ viewport: { width: 1440, height: 1100 }, colorScheme: scheme, forcedColors: forced ? 'active' : 'none' })
      try {
        await page.goto(pathToFileURL(join(out, part + '.html')).href + '#' + look + '-' + scheme)
        await page.evaluate(async () => {
          await document.fonts.ready
          const missing = [...document.querySelectorAll('body *')].find(e => e.localName.startsWith('ui-') && !customElements.get(e.localName))
          if (missing) throw Error('not registered: ' + missing.localName)
        })
        const rest = await capture(page, id)
        for (const key of keys.slice(0, -1)) {
          await page.keyboard.press(key)
          await page.waitForTimeout(320)
        }
        const before = keys.length > 1 ? await capture(page, id) : rest
        await page.keyboard.press(keys.at(-1))
        const on = await capture(page, id)
        writeFileSync(join(out, label + '.png'), on.png)
        let off = name === 'popover-closed' ? rest : before
        if (away) {
          await page.keyboard.press(away)
          off = await capture(page, id)
        }
        writeFileSync(join(out, label + '-off.png'), off.png)
        const sides = await page.evaluate(pixels, { images: [on, off].map(s => s.png.toString('base64')), rect: on.rect })
        const moved = new Set()
        let compared = 0
        for (const other of [before, off]) for (const [word, pos] of Object.entries(on.words)) {
          const was = other.words[word]
          if (!was) continue
          compared++
          if (pos.some((v, i) => Math.abs(v - was[i]) > 0.01)) moved.add(word)
        }
        const mark = sides.filter(s => s.stripe).length >= 2
        if (name.startsWith('wrong-')) {
          const atRest = name === 'wrong-unfocused'
          const edge = atRest ? await page.evaluate(pixels, {
            images: [on, rest].map(s => s.png.toString('base64')), rect: on.wrongRect,
          }) : sides
          result.wrongField = { id: 'text-field-email', sides: edge, focused: on.focus === 'text-field-email', mark: edge.filter(s => s.stripe).length >= 2 }
        }
        Object.assign(result, { focus: on.focus, offFocus: off.focus, visible: on.visible, sides, mark, compared,
          moved: [...moved], open: on.open, forced: on.forced, scheme: on.scheme })
        result.ok = on.visible && off.focus !== id && !!off.rect.width && mark && compared > 0 && !moved.size &&
          on.forced === forced && on.scheme === scheme && (!popup || on.open.includes(popup)) &&
          (name !== 'submenu-open' || on.open.includes('menubar-file-content')) &&
          (name !== 'popover-closed' || (before.open.includes('popover-link-content') && !on.open.includes('popover-link-content'))) &&
          (!result.wrongField || (on.wrong && result.wrongField.mark === result.wrongField.focused))
      } catch (e) {
        result.error = e.message
      } finally {
        save()
        console.log(JSON.stringify(result))
        await page.close()
      }
    }
  }
} finally {
  await browser.close()
}
if (!results.length || results.some(r => !r.ok)) process.exitCode = 1
