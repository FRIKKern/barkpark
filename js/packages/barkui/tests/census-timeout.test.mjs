import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it, vi } from 'vitest'
import { pressed } from '../check/proofs.mjs'

it('fails a press step when the top-layer census does not answer', async ({ onTestFinished }) => {
  const dir = mkdtempSync(join(tmpdir(), 'barkui-census-'))
  onTestFinished(() => rmSync(dir, { recursive: true, force: true }))
  const press = join(dir, 'press.mjs')
  const step = 'Tab reaches the first checkbox'
  writeFileSync(press, `export const steps = [{ name: ${JSON.stringify(step)}, keys: ['Tab'], expect: () => true }]`)

  const styles = { sheets: [], adopted: [], animated: [] }
  const { promise: censusStarted, resolve: startCensus } = Promise.withResolvers()
  const cdp = {
    on() {},
    async send(method, { expression } = {}) {
      if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'frame' } } }
      if (method === 'Page.createIsolatedWorld') return { executionContextId: 1 }
      if (method === 'Runtime.getProperties') return { result: [] }
      if (method !== 'Runtime.evaluate') return {}
      if (expression.startsWith('__barkCensus(')) {
        startCensus()
        return new Promise(() => {})
      }
      if (expression.startsWith('__barkHolders(')) return { result: { objectId: 'holders' } }
      if (expression.startsWith('__barkPlacement(') || expression.includes('__barkCheck.unnamed(')) return { result: { value: [] } }
      if (expression.includes('motionOffList()')) return { result: { value: { files: [], off: [] } } }
      if (expression.includes('function snapshot(')) return { result: { value: styles } }
      return { result: { value: true } }
    },
  }
  const pages = []
  const context = {
    pages: () => pages,
    on() {},
    async close() {},
    async newCDPSession() { return cdp },
    async newPage() {
      const page = {
        context: () => context,
        on() {},
        async goto() {},
        async waitForSelector() {},
        clock: { async install() {}, async pauseAt() {}, async runFor() {} },
        keyboard: { async press() {} },
      }
      pages.push(page)
      return page
    },
  }

  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  try {
    const ctx = {
      browser: { newContext: async () => context },
      url: 'file:///showroom.html',
      part: 'checkbox',
      styles,
      states: false,
      log() {},
    }
    const result = pressed(ctx, { name: 'checkbox', json: {}, press }, ['base'])
    await Promise.race([censusStarted, result])
    await vi.advanceTimersByTimeAsync(5000)
    const detail = 'barkCensus Runtime.evaluate timed out after 5s'
    await expect(result).resolves.toMatchObject({
      light: { pass: false, detail: `${step}: ${detail}` },
      steps: [{ name: step, pass: false, detail }],
    })
  } finally {
    vi.useRealTimers()
  }
})
