import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { createContext, runInContext } from 'node:vm'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { partsDir } from '../build/parts.mjs'
import { buildShowroom } from '../build/showroom.mjs'
import { launch } from '../check/acts.mjs'
import { runCheck } from '../check/check.mjs'
import { copyAs, edit } from '../check/copy.mjs'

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
      const html = readFileSync(file, 'utf8')
      const controls = []
      const stages = new Map([...html.matchAll(/data-part="([^"]+)"/g)].map(([, part]) => {
        const stage = { dataset: { part }, querySelectorAll: () => [] }
        stage.append = (input) => {
          input.closest = () => stage
          controls.push(input)
        }
        return [`[data-part="${part}"]`, stage]
      }))
      const loaded = Promise.withResolvers()
      ready = loaded.promise
      const script = html.match(/<script src="([^"]+)"/)[1]
      world = createContext({
        URL, URLSearchParams, location: new URL(url),
        HTMLFormElement: class {},
        requestAnimationFrame: (fn) => fn(),
        document: {
          fonts: [], forms: [],
          documentElement: { setAttribute: (key) => { if (key === 'data-ready') loaded.resolve() } },
          querySelector: (selector) => stages.get(selector) ?? null,
          querySelectorAll: (selector) => selector.endsWith('[name]:not([name=""])') ? controls.filter((input) => input.name) : [],
          createElement: (tag) => ({ form: null, matches: (selector) => selector.split(', ').includes(tag), getAttribute(key) { return this[key] } }),
        },
      })
      runInContext(readFileSync(join(dirname(file), script), 'utf8'), world)
    },
    waitForSelector: () => ready,
    evaluate: (fn) => runInContext(`(${fn})()`, world),
  }
}

let scratch, dir, out, proofFile
beforeEach(() => {
  scratch = mkdtempSync(join(tmpdir(), 'barkui-cross-group-'))
  dir = join(scratch, 'parts')
  out = join(scratch, 'job')
  proofFile = join(scratch, 'proof.json')
  const button = join(dir, 'button')
  cpSync(join(partsDir, 'button'), button, { recursive: true })
  // The fixtures exercise the demo bundle without a React renderer or SDK custom elements.
  edit(join(button, 'part.json'), (text) => JSON.stringify({ ...JSON.parse(text), imports: [], react: false }, null, 2))
  copyAs(button, 'other-button')
  copyAs(button, 'zz-button')
  launch.mockResolvedValue({
    newContext: async () => ({ newPage: async () => showroomPage(), close: async () => {} }),
    version: () => 'test',
    close: async () => {},
  })
})
afterEach(() => rmSync(scratch, { recursive: true, force: true }))

it('turns off an old button press receipt when only a foreign demo changes', async () => {
  const { ok, proof } = await runCheck({ dir, out, proofFile, names: ['button'], only: ['pressed'], log: () => {} })
  expect(ok).toBe(true)
  expect(proof.parts.button.lights.pressed.pass).toBe(true)
  const full = join(scratch, 'full')
  const build = () => buildShowroom({ dir, out: full, proof: proofFile, quiet: true })
  const light = (path) => readFileSync(path, 'utf8').match(/data-light="pressed" data-on="(true|false)"/)[1]
  expect(light(join(out, 'index.html'))).toBe('true')
  expect(light((await build()).file)).toBe('true')

  writeFileSync(join(dir, 'zz-button', 'demo.mjs'), `export default function (root) {
    document.querySelector('#button-primary').disabled = true
  }`)
  const changed = await build()
  expect(readFileSync(join(full, 'showroom.js'), 'utf8')).toMatch(/querySelector\(["']#button-primary["']\)\.disabled/)
  expect(changed.parts.find((part) => part.name === 'button').hash).toBe(proof.parts.button.hash)
  expect(light(changed.file)).toBe('false')
})

it('refuses the same unowned hidden input name added by demos in two groups', async () => {
  for (const name of ['button', 'zz-button']) {
    writeFileSync(join(dir, name, 'demo.mjs'), `export default function (root) {
      const input = document.createElement('input')
      input.type = 'hidden'
      input.name = 'shipping-speed'
      root.append(input)
    }`)
  }
  const logs = []
  const result = await runCheck({ dir, out, proofFile, names: ['button'], only: ['pressed'], log: (line) => logs.push(line) })
  expect(result).toEqual({ ok: false, proof: null })
  expect(logs.join('\n')).toContain('form name "shipping-speed" is shared by parts/button, parts/zz-button')
})
