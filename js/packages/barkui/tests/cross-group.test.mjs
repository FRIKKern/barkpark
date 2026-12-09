import { appendFileSync, cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { createContext, runInContext } from 'node:vm'
import { afterAll, afterEach, beforeAll, beforeEach, expect, it, vi } from 'vitest'
import { builtinEnvironments } from 'vitest/runtime'
import * as showroom from '../build/showroom.mjs'
import { launch } from '../check/acts.mjs'
import { runCheck } from '../check/check.mjs'
import { installedUiSdkVersion, webCssPath } from '../sdk/assets.mjs'

const cssCopies = vi.hoisted(() => new Map())
vi.mock('node:fs', async (original) => {
  const fs = await original()
  return { ...fs, readFileSync: (path, ...args) => fs.readFileSync(cssCopies.get(path) ?? path, ...args) }
})
vi.mock('../check/acts.mjs', async (original) => ({ ...await original(), launch: vi.fn() }))
vi.mock('../check/cssom.mjs', () => ({
  readPartCss: async () => ({ found: [], rules: [], entries: [] }),
  sameAsShipped: async () => [],
}))
vi.mock('../check/guard.mjs', async (original) => ({ ...await original(), styleReader: async () => () => ({}) }))
vi.mock('../check/proofs.mjs', async (original) => ({
  ...await original(),
  pressed: async () => ({ light: { pass: true }, steps: [] }),
}))

// Run the built script and the check's evaluate callback in the same DOM fixture. Each goto has
// fresh stages and controls, like the showroom and its separate style baseline.
function showroomPage() {
  let world
  let ready
  return {
    async goto(url) {
      const file = fileURLToPath(url)
      const { DOMParser, HTMLFormElement } = runInContext('({ DOMParser, HTMLFormElement })', dom.getVmContext())
      const document = new DOMParser().parseFromString(readFileSync(file, 'utf8'), 'text/html')
      Object.defineProperty(document, 'fonts', { value: [] })
      const loaded = Promise.withResolvers()
      ready = loaded.promise
      const script = document.querySelector('script[src]').getAttribute('src')
      world = createContext({
        URL, URLSearchParams, location: new URL(url), document, HTMLFormElement,
        requestAnimationFrame: (fn) => {
          fn()
          loaded.resolve()
        },
      })
      runInContext(readFileSync(join(dirname(file), script), 'utf8'), world)
    },
    waitForSelector: () => ready,
    evaluate: (fn) => runInContext(`(${fn})()`, world),
  }
}

const { buildShowroom, root } = showroom
const buttonCheck = { names: ['button'], only: ['pressed'], log: () => {} }
const group = ['button', 'other-button']

function writeParts(dir) {
  // The first two parts form the job's visible group. The last part belongs to another group.
  for (const name of ['button', 'other-button', 'zz-button']) {
    const part = join(dir, name)
    mkdirSync(part, { recursive: true })
    writeFileSync(join(part, 'part.json'), JSON.stringify({ name, family: 'action', element: 'button', summary: 'Runs an action.', imports: [] }))
    writeFileSync(join(part, 'part.css'), '')
    writeFileSync(join(part, 'example.html'), `<button id="${name}-primary" type="button">Press</button>\n`)
    writeFileSync(join(part, 'press.mjs'), 'export default async function press() {}\n')
  }
  writeFileSync(join(dir, 'zz-button', 'demo.mjs'), 'export default function (root) { root.querySelector("button").disabled = false }\n')
}

let dom, fixtures, bareBuild, receipt, receiptFile, fullWithReceipt, groupWithReceipt
beforeAll(async () => {
  dom = await builtinEnvironments.jsdom.setupVM({ jsdom: { runScripts: 'outside-only' } })
  launch.mockResolvedValue({
    newContext: async () => ({ newPage: async () => showroomPage(), close: async () => {} }),
    version: () => 'test',
    close: async () => {},
  })

  fixtures = mkdtempSync(join(tmpdir(), 'barkui-cross-group-fixture-'))
  const dir = join(fixtures, 'parts')
  const out = join(fixtures, 'job')
  receiptFile = join(fixtures, 'proof.json')
  writeParts(dir)

  // Only demos change in the form cases. The style baseline omits demos, so reuse its page.
  // The checker still builds and reads the full showroom with each case's demos.
  const bare = await buildShowroom({ dir, out: join(fixtures, 'bare'), proof: receiptFile, quiet: true, bare: true })
  bareBuild = vi.spyOn(showroom, 'buildShowroom')
    .mockImplementation(async (options) => options.bare ? bare : buildShowroom(options))

  // Issue one receipt through the checker. The invalidation cases all start with that same receipt.
  const { ok, proof } = await runCheck({ dir, out, proofFile: receiptFile, ...buttonCheck })
  expect(ok).toBe(true)
  expect(proof.parts.button.lights.pressed.pass).toBe(true)
  receipt = proof
  groupWithReceipt = join(out, 'index.html')
  const full = await buildShowroom({ dir, out: join(fixtures, 'full'), proof: receiptFile, quiet: true })
  fullWithReceipt = full.file
})
afterAll(async () => {
  bareBuild?.mockRestore()
  if (fixtures) rmSync(fixtures, { recursive: true, force: true })
  await dom?.teardown()
})

let scratch, dir, out, proofFile
beforeEach(() => {
  scratch = mkdtempSync(join(tmpdir(), 'barkui-cross-group-'))
  dir = join(scratch, 'parts')
  out = join(scratch, 'job')
  proofFile = join(scratch, 'proof.json')
  cpSync(join(fixtures, 'parts'), dir, { recursive: true })
})
afterEach(() => {
  cssCopies.clear()
  rmSync(scratch, { recursive: true, force: true })
})

const pressedLight = (path) => readFileSync(path, 'utf8').match(/data-light="pressed" data-on="(true|false)"/)[1]
const buildWithReceipt = (out, showNames) => buildShowroom({ dir, out, proof: receiptFile, quiet: true, showNames })

it('turns off an old button press receipt when only a foreign demo changes', async () => {
  const full = join(scratch, 'full')
  expect(readFileSync(groupWithReceipt, 'utf8')).not.toContain('data-part="zz-button"')
  expect(pressedLight(groupWithReceipt)).toBe('true')

  writeFileSync(join(dir, 'zz-button', 'demo.mjs'), `export default function (root) {
    document.querySelector('#button-primary').disabled = true
  }`)
  const changed = await buildWithReceipt(full)
  expect(readFileSync(join(full, 'showroom.js'), 'utf8')).toMatch(/querySelector\(["']#button-primary["']\)\.disabled/)
  expect(changed.parts.find((part) => part.name === 'button').hash).toBe(receipt.parts.button.hash)
  expect(pressedLight(changed.file)).toBe('false')
})

it.each([
  ['the SDK stylesheet at the same version', webCssPath(), 'barkui.css'],
  ['showroom.css', join(root, 'build', 'showroom.css'), 'showroom.css'],
])('turns off old press receipts on both pages when %s changes', async (_, source, output) => {
  const version = installedUiSdkVersion()
  const full = join(scratch, 'full')
  expect(pressedLight(fullWithReceipt)).toBe('true')
  expect(pressedLight(groupWithReceipt)).toBe('true')

  const copy = join(scratch, 'edited.css')
  const rule = '.sr-stage { padding: 123px }'
  cpSync(source, copy)
  appendFileSync(copy, `\n${rule}\n`)
  cssCopies.set(source, copy)
  expect(installedUiSdkVersion()).toBe(version)

  for (const [dest, names] of [[full, null], [out, group]]) {
    const { file } = await buildWithReceipt(dest, names)
    expect(readFileSync(join(dest, output), 'utf8')).toContain(rule)
    expect.soft(pressedLight(file), dest).toBe('false')
  }
})

it('keeps press receipts when an unimported file and a part README change', async () => {
  writeFileSync(join(dir, 'zz-button', 'unused.mjs'), 'export const unused = true\n')
  writeFileSync(join(dir, 'zz-button', 'README.md'), 'Extra notes\n')
  const { foundation, file } = await buildWithReceipt(out)
  expect(foundation).toBe(receipt.foundation)
  expect(pressedLight(file)).toBe('true')
})

it.each(['flat', 'wrapped'])('refuses an unowned hidden input name shared with a %s stage', async (layout) => {
  for (const name of ['button', 'zz-button']) {
    const wrap = layout === 'wrapped' && name === 'zz-button' ? `
      const wrapper = document.createElement('div')
      root.before(wrapper)
      wrapper.append(root)` : ''
    writeFileSync(join(dir, name, 'demo.mjs'), `export default function (root) {
      const input = document.createElement('input')
      input.type = 'hidden'
      input.name = 'shipping-speed'
      root.append(input)${wrap}
    }`)
  }
  const logs = []
  const result = await runCheck({ dir, out, proofFile, ...buttonCheck, log: (line) => logs.push(line) })
  expect(result).toEqual({ ok: false, proof: null })
  expect(logs.join('\n')).toContain('form name "shipping-speed" is shared by parts/button, parts/zz-button')
})

it('allows the same control name in distinct forms and repeated unowned names within a part', async () => {
  for (const name of ['button', 'zz-button']) {
    writeFileSync(join(dir, name, 'demo.mjs'), `export default function (root) {
      const form = document.createElement('form')
      root.append(form)
      const input = document.createElement('input')
      input.name = 'shipping-speed'
      form.append(input)
      if (root.dataset.part === 'button') {
        const unowned = document.createElement('input')
        unowned.name = 'shipping-speed'
        root.append(unowned, unowned.cloneNode())
      }
    }`)
  }
  const { ok } = await runCheck({ dir, out, proofFile, ...buttonCheck })
  expect(ok).toBe(true)
})
