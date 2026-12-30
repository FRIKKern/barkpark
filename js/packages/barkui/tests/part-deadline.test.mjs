import { EventEmitter } from 'node:events'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { launch } from '../check/acts.mjs'
import { capture, captureSentence } from '../check/capture.mjs'
import { PART_MS, runCheck } from '../check/check.mjs'
import { closePage } from '../check/limit.mjs'
import { open, pressed } from '../check/proofs.mjs'

vi.mock('../build/showroom.mjs', async (original) => ({
  ...await original(),
  buildShowroom: async ({ out }) => ({
    file: join(out, 'index.html'),
    parts: ['first', 'second'].map((name) => ({ name, json: {}, hash: name })),
  }),
}))
vi.mock('../check/acts.mjs', async (original) => ({ ...await original(), launch: vi.fn() }))
vi.mock('../check/capacity.mjs', async (original) => ({ ...await original(), AT_ONCE: 1 }))
vi.mock('../check/cssom.mjs', () => ({
  readPartCss: async () => ({ found: [], rules: [], entries: [] }),
  sameAsShipped: async () => [],
}))
vi.mock('../check/part-page.mjs', async (original) => ({ ...await original(), writePartPage: (file) => file }))
vi.mock('../check/proofs.mjs', async (original) => ({
  ...await original(),
  assertFormNames: async () => {},
  styleBaseline: async () => ({ sheets: [], adopted: [], animated: [] }),
  pressed: vi.fn(),
}))

function browserWith(evaluate, close = async () => {}) {
  const commands = []
  const contexts = []
  const browser = {
    version: () => 'test',
    async close() {},
    async newContext() {
      const pages = []
      const context = Object.assign(new EventEmitter(), {
        pages: () => pages,
        close: vi.fn(async () => {
          await close(pages)
          context.emit('close')
        }),
        async newPage() {
          const page = Object.assign(new EventEmitter(), {
            context: () => context,
            async goto() {},
            async waitForSelector() {},
            async screenshot() { commands.push('screenshot') },
          })
          pages.push(page)
          return page
        },
        async newCDPSession() {
          return {
            on() {},
            async send(method, { expression } = {}) {
              commands.push(expression ?? method)
              if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'frame' } } }
              if (method === 'Page.createIsolatedWorld') return { executionContextId: 1 }
              if (method === 'Runtime.getProperties') return { result: [] }
              if (method !== 'Runtime.evaluate') return {}
              if (expression.includes('motionOffList()')) return { result: { value: { files: [], off: [] } } }
              if (expression.includes('function snapshot(')) return { result: { value: { sheets: [], adopted: [], animated: [] } } }
              if (expression.startsWith('__barkHolders(')) return { result: { objectId: 'holders' } }
              if (expression.startsWith('__barkPlacement(')) return { result: { value: [] } }
              return { result: { value: await evaluate(expression) } }
            },
          }
        },
      })
      contexts.push(context)
      return context
    },
  }
  launch.mockResolvedValue(browser)
  return { browser, contexts, commands }
}

let scratch
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  pressed.mockClear()
  scratch = mkdtempSync(join(tmpdir(), 'barkui-part-deadline-'))
})
afterEach(() => {
  vi.useRealTimers()
  rmSync(scratch, { recursive: true, force: true })
})

const run = (log = () => {}) => runCheck({ out: scratch, proofFile: join(scratch, 'proof.json'), only: ['pressed'], log })
const passed = () => ({ light: { pass: true, detail: 'passed' }, steps: [] })

it('names the longest page-helper call for each part', async () => {
  browserWith(() => true)
  vi.mocked(pressed).mockImplementation(async (ctx) => {
    const page = await open(ctx)
    await closePage(page)
    return passed()
  })
  const logs = []
  await run((line) => logs.push(line))
  expect(logs.filter((line) => line.startsWith('  longest'))).toEqual(['first', 'second'].map((part) =>
    expect.stringMatching(new RegExp(`^  longest page-helper call: .* ${part} .*total=[0-9]+ms`))))
})

it('abandons both showroom and reference reads and closes every context before the next part', async () => {
  const startReading = Promise.withResolvers()
  const measure = Promise.withResolvers()
  const covered = Promise.withResolvers()
  const reference = new Promise(() => {})
  const finishClosing = Promise.withResolvers()
  const { contexts, commands } = browserWith((expression) => {
    if (expression.includes('barkFullShot === true, w, h')) return measure.promise
    if (expression.includes('function cover(')) return covered.promise
    if (expression.includes('stalled reference')) return reference
    return true
  }, () => finishClosing.promise)
  let outcomes
  let judged
  let nextPart = false
  pressed.mockImplementation(async (ctx) => {
    if (ctx.part === 'second') {
      nextPart = true
      return passed()
    }
    judged = ctx.judged
    const [page, other] = await Promise.all([open(ctx), open(ctx)])
    await startReading.promise
    outcomes = await Promise.allSettled([
      capture(page, page.barkCheck, { x: 0, y: 0, w: 1, h: 1 }),
      other.barkCover(),
      page.barkRef.world(() => 'stalled reference'),
    ])
    return passed()
  })
  const result = run()
  await vi.advanceTimersByTimeAsync(PART_MS - 1)
  startReading.resolve()
  await vi.advanceTimersByTimeAsync(0)
  expect(commands.filter((c) => /barkFullShot === true, w, h|function cover\(|stalled reference/.test(c))).toHaveLength(3)
  const count = commands.length
  const counters = captureSentence()

  await vi.advanceTimersByTimeAsync(1)
  expect.soft({ closes: contexts.map((context) => context.close.mock.calls.length), nextPart }).toEqual({
    closes: [1, 1], nextPart: false,
  })
  const deadline = 'part first timed out after 360s'
  expect.soft(outcomes).toEqual(Array.from({ length: 3 }, () => ({
    status: 'rejected', reason: expect.objectContaining({ message: deadline }),
  })))

  finishClosing.resolve()
  const { proof } = await result
  expect(nextPart).toBe(true)
  expect(proof.parts.first.failed).toBe(deadline)
  expect(proof.parts.second.failed).toBeUndefined()
  measure.resolve([0, 0, 0, 0, 2, 2, 1, true, 2, 2])
  covered.resolve({ hits: [1], branches: [] })
  await vi.advanceTimersByTimeAsync(0)
  expect.soft(commands.slice(count)).toEqual([])
  expect.soft(captureSentence()).toBe(counters)
  expect.soft([...judged]).toEqual([])
})

it.each([false, true])('reports the first page deadline despite a late console error (part also times out: %s)', async (partTimesOut) => {
  const finishClosing = Promise.withResolvers()
  const { contexts } = browserWith(
    (expression) => expression.includes('stalled evaluation') ? new Promise(() => {}) : true,
    async ([page]) => {
      page.emit('console', { type: () => 'error', text: () => 'late console error' })
      if (partTimesOut) await finishClosing.promise
    },
  )
  pressed.mockImplementation(async (ctx) => {
    if (ctx.part === 'second') return passed()
    const page = await open(ctx)
    try {
      await page.barkCheck(() => 'stalled evaluation', null, 1000, 'reading the part')
    } catch (error) {
      return { light: { pass: false, detail: `step: ${error.message}` }, steps: [] }
    } finally {
      await closePage(page)
    }
    return passed()
  })

  const result = run()
  await vi.advanceTimersByTimeAsync(1000)
  if (partTimesOut) await vi.advanceTimersByTimeAsync(PART_MS - 1000)
  finishClosing.resolve()
  const { proof } = await result
  const deadline = proof.parts.first.failed
  expect(deadline).toMatch(/^reading the part Runtime\.evaluate timed out after 1s: first .*total=\d+ms .*waiting for first signal, page times missing$/)
  expect(contexts[0].close).toHaveBeenCalledTimes(1)
  expect({ failed: proof.parts.first.failed, errors: proof.errors }).toEqual({
    failed: deadline, errors: [deadline],
  })
})

it('fails the run when a context still has not closed after the cleanup deadline', async () => {
  const { contexts } = browserWith(() => true, () => new Promise(() => {}))
  pressed.mockImplementation(async (ctx) => {
    if (ctx.part === 'second') return passed()
    await open(ctx)
    return new Promise(() => {})
  })

  let result
  const running = run().then((value) => { result = value })
  await vi.advanceTimersByTimeAsync(PART_MS + 4999)
  expect(contexts[0].close).toHaveBeenCalledTimes(1)
  expect(pressed).toHaveBeenCalledTimes(1)
  expect(result).toBeUndefined()

  await vi.advanceTimersByTimeAsync(1)
  expect(result).toMatchObject({
    ok: false,
    proof: {
      parts: { first: { failed: 'part first cleanup failed: closing browser contexts timed out after 5s' } },
    },
  })
  expect(pressed).toHaveBeenCalledTimes(1)
  expect(result.proof.parts.second).toBeUndefined()
  expect(JSON.parse(readFileSync(join(scratch, 'proof.json'), 'utf8'))).toEqual(result.proof)
  await running
})

it('fails the run when closing a context rejects', async () => {
  const { contexts } = browserWith(() => true, async () => { throw new Error('close rejected') })
  pressed.mockImplementation(async (ctx) => {
    if (ctx.part === 'second') return passed()
    await open(ctx)
    return new Promise(() => {})
  })

  const result = run()
  await vi.advanceTimersByTimeAsync(PART_MS)
  const { ok, proof } = await result
  expect(contexts[0].close).toHaveBeenCalledTimes(1)
  expect(ok).toBe(false)
  expect(proof.parts.first.failed).toBe('part first cleanup failed: close rejected')
  expect(pressed).toHaveBeenCalledTimes(1)
})

it('waits for a pending context to open and close before starting the next part', async () => {
  const finishOpening = Promise.withResolvers()
  const finishClosing = Promise.withResolvers()
  const { browser, contexts } = browserWith(() => true, () => finishClosing.promise)
  const newContext = browser.newContext
  const opening = vi.spyOn(browser, 'newContext').mockImplementationOnce(async () => {
    await finishOpening.promise
    return newContext()
  })
  pressed.mockImplementation(async (ctx) => {
    if (ctx.part === 'first') await open(ctx)
    return passed()
  })

  const result = run()
  await vi.advanceTimersByTimeAsync(PART_MS)
  expect(opening).toHaveBeenCalledTimes(1)
  expect.soft(pressed).toHaveBeenCalledTimes(1)
  expect(contexts).toHaveLength(0)

  finishOpening.resolve()
  await vi.advanceTimersByTimeAsync(0)
  expect(contexts[0].close).toHaveBeenCalledTimes(1)
  expect(contexts[0].pages()).toHaveLength(0)
  expect.soft(pressed).toHaveBeenCalledTimes(1)

  finishClosing.resolve()
  const { proof } = await result
  expect(pressed).toHaveBeenCalledTimes(2)
  expect(proof.parts.first.failed).toBe('part first timed out after 360s')
  expect(proof.parts.second.failed).toBeUndefined()
})
