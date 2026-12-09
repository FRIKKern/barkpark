import { fileURLToPath } from 'node:url'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { captureSentence } from '../check/capture.mjs'
import { eachLayer } from '../check/layers.mjs'
import { open, pressed } from '../check/proofs.mjs'
import { readView } from '../check/reading.mjs'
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
      return {
        on() {},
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
          return { result: { value: await evaluate(expression) } }
        },
      }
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
    failure: 'barkui-check decoding the background PNG with Runtime.evaluate timed out after 15s',
    laterCommands: [],
    viewsRead: 1,
    closes: 1,
  })
})

function tiledPress() {
  const restore = Promise.withResolvers()
  const started = Promise.withResolvers()
  const { ctx, commands, pages, close } = showroom((expression) => {
    if (expression.includes('k.steady(k.first)')) {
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
