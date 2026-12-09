import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it, onTestFinished, vi } from 'vitest'
import { open, pressed } from '../check/proofs.mjs'

it.each([false, true])('reports the census timeout on a stalled page (close fails: %s)', async (closeFails) => {
  const dir = mkdtempSync(join(tmpdir(), 'barkui-census-'))
  onTestFinished(() => rmSync(dir, { recursive: true, force: true }))
  const press = join(dir, 'press.mjs')
  const step = 'Tab reaches the first checkbox'
  writeFileSync(press, `export const steps = [
    { name: ${JSON.stringify(step)}, keys: ['Tab'], expect: () => true },
    { name: 'next step', keys: ['Space'], expect: () => true },
  ]`)

  const styles = { sheets: [], adopted: [], animated: [] }
  const { promise: censusStarted, resolve: startCensus } = Promise.withResolvers()
  const afterCensus = []
  let stalled = false
  const cdp = {
    on() {},
    async send(method, { expression } = {}) {
      if (stalled) {
        afterCensus.push(method)
        return new Promise(() => {})
      }
      if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'frame' } } }
      if (method === 'Page.createIsolatedWorld') return { executionContextId: 1 }
      if (method === 'Runtime.getProperties') return { result: [] }
      if (method !== 'Runtime.evaluate') return {}
      if (expression.startsWith('__barkCensus(')) {
        stalled = true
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
    close: vi.fn(async () => {
      if (closeFails) throw new Error('context close failed')
    }),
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
    void result.catch(() => {})
    await Promise.race([censusStarted, result])
    await vi.advanceTimersByTimeAsync(10000)
    const detail = 'barkCensus Runtime.evaluate timed out after 5s'
    await expect(result).resolves.toEqual({
      light: { pass: false, detail: `${step}: ${detail}` },
      steps: [{ name: step, pass: false, detail }],
    })
    expect(afterCensus).toEqual([])
    expect(context.close).toHaveBeenCalledTimes(1)
  } finally {
    vi.useRealTimers()
  }
})

it('closes both pages when a setup evaluation times out', async () => {
  const pages = []
  const context = {
    pages: () => pages,
    on() {},
    close: vi.fn(async () => { pages.length = 0 }),
    async newPage() {
      const page = {
        context: () => context,
        on() {},
        async goto() {},
        async waitForSelector() {},
      }
      pages.push(page)
      return page
    },
    async newCDPSession() {
      return {
        on() {},
        async send(method) {
          if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'frame' } } }
          if (method === 'Page.createIsolatedWorld') return { executionContextId: 1 }
          if (method === 'Runtime.evaluate') return new Promise(() => {})
        },
      }
    },
  }

  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  try {
    const result = open({ browser: { newContext: async () => context }, url: 'file:///showroom.html', part: 'checkbox' })
    const timedOut = expect(result).rejects.toThrow('barkui-check Runtime.evaluate timed out after 6s')
    await vi.advanceTimersByTimeAsync(0)
    expect(pages).toHaveLength(2)
    await vi.advanceTimersByTimeAsync(6000)
    await timedOut
    expect(context.close).toHaveBeenCalledTimes(1)
    expect(pages).toHaveLength(0)
  } finally {
    vi.useRealTimers()
  }
})
