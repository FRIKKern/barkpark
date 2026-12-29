import { EventEmitter } from 'node:events'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { fileURLToPath } from 'node:url'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { press } from '../check/acts.mjs'
import { isolate, settlePage } from '../check/guard.mjs'
import { installHelpers } from '../check/probes.mjs'
import { captureSentence, primeCapture } from '../check/capture.mjs'
import { eachLayer } from '../check/layers.mjs'
import { keyFails, open, pressed, view } from '../check/proofs.mjs'
import { readView } from '../check/reading.mjs'
import { stageOverlap } from '../check/stage-overlap.mjs'
import { readOnPages } from '../check/view-run.mjs'

const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC', 'base64')
const styles = { sheets: [], adopted: [], animated: [] }
const clip = { x: 1, y: 0, w: 1, h: 1 }

function showroom(evaluate, { closeFails = false } = {}) {
  const pages = []
  const commands = []
  const context = {
    pages: () => pages,
    on() {},
    close: vi.fn(async () => {
      if (closeFails) throw new Error('context close failed')
    }),
    async newPage() {
      const page = {
        context: () => context,
        on() {},
        async goto() {},
        async waitForSelector() {},
        clock: { async install() {}, async pauseAt() {}, async runFor() {} },
        mouse: { async move() {} },
        keyboard: { async press(key) { commands.push(key) } },
        async screenshot() {
          commands.push('screenshot')
          return png
        },
      }
      pages.push(page)
      return page
    },
    async newCDPSession() {
      const cdp = new EventEmitter()
      return Object.assign(cdp, {
        async send(method, { expression } = {}) {
          commands.push(expression ?? method)
          if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'frame' } } }
          if (method === 'Page.createIsolatedWorld') return { executionContextId: 1 }
          if (method === 'DOM.getDocument') return { root: {} }
          if (method === 'Runtime.getProperties') return { result: [] }
          if (method !== 'Runtime.evaluate') return {}
          if (expression.startsWith('__barkHolders(')) return { result: { objectId: 'holders' } }
          if (expression.startsWith('__barkCensus(') || expression.startsWith('__barkPlacement(') ||
              expression.includes('__barkCheck.unnamed(')) return { result: { value: [] } }
          if (expression.includes('motionOffList()')) return { result: { value: { files: [], off: [] } } }
          if (expression.includes('function snapshot(')) return { result: { value: styles } }
          const signal = (payload) => cdp.emit('Runtime.bindingCalled', { name: '__barkTiming', executionContextId: 1, payload })
          return { result: { value: await evaluate(expression, signal) } }
        },
      })
    },
  }
  return {
    ctx: { browser: { newContext: async () => context }, url: 'file:///showroom.html', part: 'button', errors: [], styles, states: false, log() {} },
    commands, pages, close: context.close,
  }
}

beforeEach(() => vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] }))
afterEach(() => vi.useRealTimers())

it('abandons a view when decoding behind its hidden dialog times out', async () => {
  const decode = Promise.withResolvers()
  const started = Promise.withResolvers()
  let decoding = false
  const { ctx, commands, close } = showroom((expression) => {
    if (/__barkCheck\.(?:decodeUnder|under)\(png/.test(expression) && !decoding) {
      decoding = true
      started.resolve()
      return decode.promise
    }
    if (expression.includes('const [x, y] = [Math.floor(r.left')) return null
    if (expression.includes('barkFullShot === true, w, h')) return [0, 0, 0, 0, 2, 2, 1, true, 2, 2]
    if (expression.includes('scrollX === left && scrollY === top')) return null
    if (expression.includes('__barkCheck.layers(')) return { boxes: [clip], unnamed: [] }
    if (expression.includes('Math.min(...all.map')) return clip
    return true
  }, { closeFails: true })
  const part = { name: 'button', json: { layers: [{ box: 'dialog', open: { keys: ['Enter'] }, close: { keys: ['Escape'] } }] } }
  const read = vi.fn((page) => eachLayer(page, part, async () => (await readView(page, part), [])))
  const result = readOnPages({
    views: [{ skin: 'base', scheme: 'light' }, { skin: 'base', scheme: 'dark' }],
    pages: 1, what: 'the skins light', open: () => open(ctx), read,
  })
  const outcome = result.catch((error) => error.message)
  await Promise.race([started.promise, outcome])
  await vi.advanceTimersByTimeAsync(0)
  expect(commands.some((command) => command.includes('hideLayers(true)'))).toBe(true)
  const count = commands.length
  await vi.advanceTimersByTimeAsync(15000)
  const failure = await outcome
  decode.resolve()
  await vi.advanceTimersByTimeAsync(0)
  expect({ failure, laterCommands: commands.slice(count), viewsRead: read.mock.calls.length, closes: close.mock.calls.length }).toEqual({
    failure: expect.stringMatching(/^barkui-check decoding the background PNG with Runtime\.evaluate timed out after 15s: button .*total=\d+ms .*waiting for first signal, page times missing$/),
    laterCommands: [],
    viewsRead: 1,
    closes: 1,
  })
})

function tiledPress() {
  const restore = Promise.withResolvers()
  const started = Promise.withResolvers()
  const { ctx, commands, pages, close } = showroom((expression) => {
    if (expression.includes('k.steady(k.first, mark)')) {
      started.resolve()
      return restore.promise
    }
    if (expression.includes('stalled read')) return new Promise(() => {})
    if (expression.includes('const [x, y] = [Math.floor(r.left')) return null
    if (expression.includes('checkVisibility()')) return { clip, ground: [255, 255, 255] }
    if (expression.includes('barkFullShot === true, w, h')) return [0, 0, 0, 0, 1, 1, 1, true, 2, 1]
    if (expression.includes('const cuts =')) return { pieces: [{ ...clip, home: true }], view: [0, 0] }
    if (expression.includes('scrollX === scroll[0]')) return null
    return true
  })
  const part = { name: 'button', json: {}, press: fileURLToPath(new URL('./fixtures/ink-press.mjs', import.meta.url)) }
  const result = pressed(ctx, part, ['base'])
  return { started: started.promise, restore: restore.resolve, commands, pages, close, result }
}

it('lets a press read ink when tiled restore takes six seconds', async () => {
  const { started, restore, result, close } = tiledPress()
  await Promise.race([started, result])
  await vi.advanceTimersByTimeAsync(6000)
  restore()
  await expect(result).resolves.toMatchObject({ light: { pass: true } })
  expect(close).toHaveBeenCalledTimes(1)
})

it('discards a tiled restore reply after another call abandons the page', async () => {
  const { started, restore, commands, pages, close, result } = tiledPress()
  await Promise.race([started, result])
  const probe = pages[0].barkCheck(() => 'stalled read', null, 1000).catch((error) => error.message)
  await vi.advanceTimersByTimeAsync(5000)
  const reading = await probe
  const outcome = await result
  expect(close).toHaveBeenCalledTimes(1)
  const counters = captureSentence()
  const count = commands.length
  restore()
  await vi.advanceTimersByTimeAsync(1000)
  expect({ counters: captureSentence(), commands: commands.slice(count), detail: outcome.steps[0]?.detail }).toEqual({
    counters, commands: [], detail: reading,
  })
})

it.each([
  ['waiting', 'waiting for first signal, page times missing'],
  ['rest', 'sent → waiting for initial rest=990ms, since last signal=10ms'],
  ['function', 'sent → waiting for initial rest=990ms, waiting for initial rest → function=4ms, since last signal=6ms'],
])('names the call and times each stage when stuck in %s', async (stage, times) => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  const cdp = Object.assign(new EventEmitter(), { send })
  const never = new Promise(() => {})
  const world = {
    performance,
    __barkCheck: { toRest: () => stage === 'rest' ? never : new Promise((resolve) => setTimeout(resolve, 4)) },
  }
  async function send(method, params) {
    if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'main' } } }
    if (method === 'Page.createIsolatedWorld') return { executionContextId: 7 }
    if (method === 'Runtime.addBinding') {
      world[params.name] = (payload) => cdp.emit('Runtime.bindingCalled', { name: params.name, executionContextId: 7, payload })
    }
    if (method !== 'Runtime.evaluate') return {}
    if (stage === 'waiting') return never
    await new Promise((resolve) => setTimeout(resolve, 990))
    return runInNewContext(params.expression, world)
  }
  const page = { context: () => ({ newCDPSession: async () => cdp }) }
  const run = await isolate(page, 'barkui-check', { part: 'button', skin: 'fjord', scheme: 'dark', surface: 'base' })
  const result = run(function readButton() { return new Promise(() => {}) }, null, 1000).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(1000)
  const message = await result
  expect(message).toMatch(/^barkui-check Runtime\.evaluate timed out after 1s: button fjord dark base .*readButton .*page-deadline\.test\.mjs:\d+/)
  expect(message).toContain('total=1000ms')
  expect(message).toContain(times)
})

// Exercise the expression sent over CDP, including failures inside the isolated world.
async function rig({ binding = true, reply = 0, late = 0 } = {}) {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  const cdp = Object.assign(new EventEmitter(), { send })
  const world = { performance: { now: () => performance.now(), timeOrigin: performance.timeOrigin }, window: null }
  world.window = world
  async function send(method, params) {
    if (method === 'Page.getFrameTree') return { frameTree: { frame: { id: 'main' } } }
    if (method === 'Page.createIsolatedWorld') return { executionContextId: 7 }
    if (method === 'Runtime.addBinding' && binding) {
      let count = 0
      world[params.name] = (payload) => {
        const emit = () => cdp.emit('Runtime.bindingCalled', { name: params.name, executionContextId: 7, payload })
        if (late && ++count === 3) setTimeout(emit, late)
        else emit()
      }
    }
    if (method !== 'Runtime.evaluate') return {}
    const value = await runInNewContext(params.expression, world)
    if (reply) await new Promise((resolve) => setTimeout(resolve, reply))
    return { result: { value } }
  }
  const at = { part: 'button', skin: 'neutral', scheme: 'light', surface: 'base', partPages: {} }
  const page = { context: () => ({ newCDPSession: async () => cdp }), keyboard: { press: async () => {} } }
  const run = Object.assign(await isolate(page, 'barkui-check', at), { view: at })
  page.barkCheck = run
  return { page, run, world, at }
}

function waitHelpers(globals) {
  const body = installHelpers.toString()
  const helpers = body.slice(body.indexOf(globals.toRest ? 'const afterAct =' : 'const toRest ='), body.lastIndexOf('const raw ='))
  return runInNewContext(`${helpers}\n;({ afterAct, still, settle, toRest })`, globals)
}

it('names the first inner frame wait in the layer and rest self-tests', async () => {
  for (const [file, count] of [['layer', 1], ['rest', 9]]) {
    // Run the actual single-line calls, including their callback signatures, through isolate.
    const source = readFileSync(new URL(`../check/${file}-cases.mjs`, import.meta.url), 'utf8')
    const calls = source.match(/(?:page\.barkCheck|page\.barkRef\.world|world|W)\(.*window\.__barkCheck\.(?:settle|still)\(.*$/gm)
    expect(calls).toHaveLength(count)
    for (const call of calls) {
      const { page, run, world } = await rig()
      const frame = vi.fn(() => new Promise(() => {}))
      // The initial gate sees no motion. The next check needs a frame.
      world.__barkCheck = waitHelpers({
        frame, performance, lists: { restWaitMs: 2000 }, look: () => [], across: [], scroll: { count: 0 },
        moving: vi.fn(() => ['motion']).mockReturnValueOnce([]), scrolling: () => [],
      })
      world.scrollTo = () => {}
      world.document = { getElementById: () => ({ showPopover() {} }) }
      page.barkRef = { world: run }
      const result = runInNewContext(call, { page, W: run, world: run, most: 10, top: 5, v: { x: 0, y: 0 } }).catch((e) => e.message)
      await vi.advanceTimersByTimeAsync(6000)
      expect(frame).toHaveBeenCalledTimes(1)
      const wait = file === 'layer' ? 'waiting for rest, frames and colours' : 'waiting for rest'
      expect.soft(await result, call).toContain(`→ ${wait}=0ms, since last signal=6000ms (finish missing)`)
    }
  }
})

it('reports a stall after a successful wait as function again', async () => {
  for (const helper of ['still', 'afterAct', 'settle', 'settle to limit']) {
    const { run, world } = await rig()
    const next = vi.fn(() => new Promise(() => {}))
    const read = vi.fn(() => ({ color: helper === 'settle' ? 'red' : performance.now() }))
    world.__barkCheck = waitHelpers({
      toRest: async () => {}, frame: async () => {}, atRest() {}, moving: () => [], scrolling: () => [],
      intoView: () => null, changing() {}, setTimeout, document: { querySelectorAll: () => [{}] }, raw: { getComputedStyle: read },
    })
    world.next = next
    const result = run(async (name, mark) => {
      const h = window.__barkCheck
      if (name === 'still') await h.still('reading', mark)
      else if (name === 'afterAct') await h.afterAct(['click', 'pointer'], mark)
      else await h.settle(mark)
      return window.next()
    }, helper).catch((e) => e.message)
    await vi.advanceTimersByTimeAsync(6000)
    expect(next).toHaveBeenCalledTimes(1)
    if (helper.startsWith('settle')) expect(read).toHaveBeenCalledTimes(helper === 'settle' ? 2 : 41)
    expect.soft(await result, helper).toMatch(/→ waiting for rest[^=]*=\d+ms, .*→ function=\d+ms, since last signal=\d+ms \(finish missing\)$/)
  }
})

it.each([
  ['settle', settlePage],
  ['afterAct', (page) => press(page, 'Tab')],
  ['still', (page) => primeCapture(page, page.barkCheck, 'button', 'reading')],
])('reports waiting inside %s after the first gate passed', async (helper, call) => {
  const { page, world } = await rig()
  const rest = vi.fn().mockResolvedValueOnce(null).mockReturnValue(new Promise(() => {}))
  // The actual helpers, with frames ready and only the second rest gate held.
  world.__barkCheck = waitHelpers({ frame: async () => {}, focused: () => null, toRest: rest })
  const result = call(page).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(8000)
  expect(rest).toHaveBeenCalledTimes(2)
  expect(await result).toMatch(/timed out .*waiting for rest/)
})

it('names the starting view and target when a switch stalls before writing', async () => {
  const { page, world } = await rig()
  const write = vi.fn()
  world.__barkCheck = { toRest: () => new Promise(() => {}), restyle: write }
  const result = view(page, 'fjord', 'dark').catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(6000)
  expect(write).not.toHaveBeenCalled()
  expect(await result).toMatch(/timed out .*neutral light base .*to fjord dark/)
})

it('names the old surface and target when changing surfaces stalls', async () => {
  const { ctx } = showroom((expression) => {
    if (expression.includes('liveBoxes(') || expression.includes('__barkCheck.moves(')) return []
    if (expression.includes('a surface set') && expression.includes('"raised"')) return new Promise(() => {})
    return true
  })
  const result = keyFails(ctx, { name: 'button', example: '<div role="option">', json: {} }).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(6000)
  expect(await result).toMatch(/timed out after 6s: button light base to raised restyle/)
})

it('does not publish a rejected view to the next call', async () => {
  const { page, run, world, at } = await rig()
  world.__barkCheck = { restyle() { throw new Error('refused') } }
  await expect(view(page, 'fjord', 'dark')).rejects.toThrow('refused')
  const result = run(() => new Promise(() => {}), null, 100).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(100)
  expect(await result).toMatch(/timed out after 0\.1s: button base anonymous/)
  expect(at.skin).not.toBe('fjord')
})

it('keeps the result without a timing binding', async () => {
  const { run, at } = await rig({ binding: false })
  await expect(run((n) => n + 1, 41)).resolves.toBe(42)
  expect(at.partPages.longest.line).toContain('missing')
})

it('preserves a page error when the clock breaks before the final mark', async () => {
  const { run } = await rig()
  await expect(run(() => {
    performance.now = () => { throw new Error('clock unavailable') }
    throw new Error('page error')
  })).rejects.toThrow('page error')
})

it('measures the gap from the finish signal until the reply', async () => {
  const { run, at } = await rig({ reply: 140 })
  const result = run(() => 42)
  await vi.advanceTimersByTimeAsync(140)
  expect(await result).toBe(42)
  expect(at.partPages.longest.line).toContain('total=140ms')
  expect(at.partPages.longest.line).toContain('reply=140ms')
})

it('does not charge a missing finish signal to work', async () => {
  const { run, at } = await rig({ late: 160, reply: 200 })
  const result = run(() => 42, null, 100).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(100)
  const message = await result
  expect(message).toMatch(/timed out .*total=100ms/)
  expect(message).not.toContain('work=')
  const line = at.partPages.longest.line
  await vi.advanceTimersByTimeAsync(100)
  expect(at.partPages.longest.line).toBe(line)
})

it('keeps the slow call’s signals when another evaluation finishes first', async () => {
  const { run, world, at } = await rig()
  const slow = Promise.withResolvers()
  world.slow = slow.promise
  const result = run(function first() { return globalThis.slow })
  await vi.advanceTimersByTimeAsync(30)
  expect(await run(() => 7)).toBe(7)
  await vi.advanceTimersByTimeAsync(70)
  slow.resolve(42)
  expect(await result).toBe(42)
  expect(at.partPages.longest.line).toMatch(/first .*total=100ms .*function → finish=100ms, reply=0ms/)
})

it('a lost binding cannot hide a rejection or prevent the next deadline', async () => {
  const { run } = await rig()
  await expect(run(() => {
    globalThis.__barkTiming = undefined
    throw new Error('page error')
  })).rejects.toThrow('page error')
  const result = run(() => new Promise(() => {}), null, 50).catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(50)
  expect(await result).toMatch(/timed out after 0\.05s: .*total=50ms .*missing/)
})

it.each([
  ['caret', 'reading', false],
  ['stageClip', 'stage-overlap', false],
  ['stageClip', 'stage-overlap', true],
])('names the wait in %s at %s (frame delivered: %s)', async (call, file, delivered) => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  const raf = vi.fn((callback) => { if (delivered) callback(42) })
  const still = vi.fn(() => new Promise(() => {}))
  const body = installHelpers.toString()
  const frame = runInNewContext(body.slice(body.indexOf('const frame ='), body.indexOf('const hasText =')) + '\nframe', { requestAnimationFrame: raf })
  const { ctx } = showroom((expression, signal) => {
    if (expression.includes('function stageClip(') || expression.includes('__barkCheck.caret(false)')) {
      return runInNewContext(expression, {
        __barkTiming: signal, window: { __barkCheck: { frame, still, caret() {}, selection() {} } },
        document: { querySelector: () => ({ getBoundingClientRect: () => ({ top: 0 }) }) }, scrollY: 0, scrollTo() {},
      })
    }
    if (expression.includes('barkFullShot === true, w, h')) return [0, 0, 0, 0, 2, 2, 1, true, 2, 2]
    if (expression.includes('scrollX === left') || expression.includes('const [x, y] = [Math.floor(r.left')) return null
    if (expression.includes('__barkCheck.layers(')) return { boxes: [] }
    if (expression.includes('__barkCheck.things(')) return { missing: [] }
    return true
  })
  const task = call === 'caret' ? readView(await open(ctx), { name: 'button', json: {} }) : stageOverlap(ctx, ['other', 'button'], ['neutral'])
  const result = task.catch((e) => e.message)
  await vi.advanceTimersByTimeAsync(6000)
  expect(raf).toHaveBeenCalledTimes(delivered ? 2 : 1)
  expect(still).toHaveBeenCalledTimes(delivered ? 1 : 0)
  const message = await result
  expect(message).toContain('Runtime.evaluate timed out after 6s: button')
  expect(message).toContain(`${call} ${file}.mjs:`)
  expect(message).toContain('→ waiting for a frame=0ms')
  expect(message.endsWith(`→ ${delivered ? 'function' : 'waiting for a frame'}=0ms, since last signal=6000ms (finish missing)`)).toBe(true)
})
