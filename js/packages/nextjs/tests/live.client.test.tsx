import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'

// next/navigation: useRouter is mocked so render-time component code can resolve it
const { routerRefreshMock } = vi.hoisted(() => ({
  routerRefreshMock: vi.fn(),
}))
vi.mock('next/navigation', () => ({
  useRouter: () => ({
    refresh: routerRefreshMock,
    push: vi.fn(),
    replace: vi.fn(),
    back: vi.fn(),
    forward: vi.fn(),
    prefetch: vi.fn(),
  }),
}))

import { act } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import {
  BarkparkLive,
  BarkparkLiveProvider,
  detectEdgeRuntime,
  startLiveSubscription,
  type StartLiveOpts,
} from '../src/client/live'
import { BarkparkEdgeRuntimeError, type BarkparkClient, type ListenEvent } from '@barkpark/core'

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

interface ControllableHandle<T = ListenEvent> extends AsyncIterable<T> {
  push(evt: T): void
  end(): void
  unsubscribe: ReturnType<typeof vi.fn>
}

function makeFakeListenHandle(): ControllableHandle {
  const queue: ListenEvent[] = []
  let resolveNext: ((evt: IteratorResult<ListenEvent>) => void) | null = null
  let ended = false

  return {
    [Symbol.asyncIterator](): AsyncIterator<ListenEvent> {
      return {
        next(): Promise<IteratorResult<ListenEvent>> {
          if (queue.length > 0) {
            const value = queue.shift()!
            return Promise.resolve({ value, done: false })
          }
          if (ended) return Promise.resolve({ value: undefined as unknown as ListenEvent, done: true })
          return new Promise((res) => {
            resolveNext = res
          })
        },
      }
    },
    push(evt) {
      if (resolveNext !== null) {
        const r = resolveNext
        resolveNext = null
        r({ value: evt, done: false })
      } else {
        queue.push(evt)
      }
    },
    end() {
      ended = true
      if (resolveNext !== null) {
        const r = resolveNext
        resolveNext = null
        r({ value: undefined as unknown as ListenEvent, done: true })
      }
    },
    unsubscribe: vi.fn(),
  }
}

function makeFakeClient(handle: ControllableHandle): BarkparkClient {
  return {
    config: {
      projectUrl: 'http://localhost:4000',
      dataset: 'production',
      apiVersion: '2026-01-01',
    },
    listen: vi.fn(() => handle),
  } as unknown as BarkparkClient
}

let container: HTMLDivElement | null = null
let root: Root | null = null

function mount(node: React.ReactNode): void {
  container = document.createElement('div')
  document.body.appendChild(container)
  root = createRoot(container)
  act(() => {
    root!.render(node)
  })
}

function unmount(): void {
  if (root !== null) {
    act(() => {
      root!.unmount()
    })
    root = null
  }
  if (container !== null) {
    container.remove()
    container = null
  }
}

beforeEach(() => {
  routerRefreshMock.mockReset()
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
})

afterEach(() => {
  unmount()
  vi.useRealTimers()
  // restore any global mutations
  delete (globalThis as { EdgeRuntime?: unknown }).EdgeRuntime
})

// ---------------------------------------------------------------------------
// detectEdgeRuntime / assertNotEdge
// ---------------------------------------------------------------------------

describe('detectEdgeRuntime (re-exported from @barkpark/core)', () => {
  it('returns null in a normal node/jsdom environment', () => {
    expect(detectEdgeRuntime()).toBeNull()
  })

  it('trips on globalThis.EdgeRuntime (Vercel Edge)', () => {
    ;(globalThis as { EdgeRuntime?: string }).EdgeRuntime = 'edge-light'
    expect(detectEdgeRuntime()).toBe('vercel-edge-runtime')
  })

  it('trips on process.env.NEXT_RUNTIME==="edge"', () => {
    const prev = process.env.NEXT_RUNTIME
    process.env.NEXT_RUNTIME = 'edge'
    try {
      expect(detectEdgeRuntime()).toBe('next-runtime-edge')
    } finally {
      if (prev === undefined) delete process.env.NEXT_RUNTIME
      else process.env.NEXT_RUNTIME = prev
    }
  })

  it('trips on globalThis.WebSocketPair (workerd)', () => {
    ;(globalThis as { WebSocketPair?: unknown }).WebSocketPair = class {}
    try {
      expect(detectEdgeRuntime()).toBe('workerd')
    } finally {
      delete (globalThis as { WebSocketPair?: unknown }).WebSocketPair
    }
  })

  // NOT COVERED HERE — and deliberately not claimed to be. This project is
  // `environment: 'jsdom'` running under node, so `process` ALWAYS exists and
  // `navigator.userAgent` is jsdom's; the browser case (`process` absent,
  // `ReadableStream` present) is unreachable from this runtime. It is covered
  // for real by the `browser` project — tests/live.browser.test.tsx, a headless
  // Playwright chromium — which is what `pnpm test` runs third.
  //
  // The comment this replaced said the browser branch was "covered structurally
  // by the source-level if-branch". That is a branch asserting about itself: it
  // had never executed in any test, and it was wrong — it matched every browser.
})

// ---------------------------------------------------------------------------
// startLiveSubscription — pure helper
// ---------------------------------------------------------------------------

describe('startLiveSubscription', () => {
  it('throws BarkparkEdgeRuntimeError when edge runtime is detected', () => {
    ;(globalThis as { EdgeRuntime?: string }).EdgeRuntime = 'workerd'
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    expect(() =>
      startLiveSubscription({ client, refresh: () => {}, debounceMs: 0, devWarnMs: 0 }),
    ).toThrow(BarkparkEdgeRuntimeError)
  })

  it('debounces refresh by 500ms and coalesces bursts into one call', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const refresh = vi.fn()
    const opts: StartLiveOpts = { client, refresh, debounceMs: 500, devWarnMs: 0 }
    const teardown = startLiveSubscription(opts)

    // Send three events in rapid succession
    handle.push({ eventId: '1', type: 'mutation' })
    handle.push({ eventId: '2', type: 'mutation' })
    handle.push({ eventId: '3', type: 'mutation' })
    // Let the async iterator drain
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    })

    // Before the debounce window elapses no refresh has fired
    vi.advanceTimersByTime(499)
    expect(refresh).not.toHaveBeenCalled()

    // After 500ms the (single) coalesced refresh fires
    vi.advanceTimersByTime(2)
    expect(refresh).toHaveBeenCalledTimes(1)

    teardown()
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
  })

  it('a welcome frame never refreshes; a mutation does', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const refresh = vi.fn()
    const teardown = startLiveSubscription({ client, refresh, debounceMs: 500, devWarnMs: 0 })

    handle.push({ eventId: '', type: 'welcome' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(1000)
    expect(refresh).not.toHaveBeenCalled()

    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(500)
    expect(refresh).toHaveBeenCalledOnce()

    teardown()
  })

  it('a welcome frame still silences the dev no-event warning', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const teardown = startLiveSubscription({
      client,
      refresh: () => {},
      debounceMs: 0,
      devWarnMs: 5000,
    })

    handle.push({ eventId: '', type: 'welcome' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(6000)

    expect(warnSpy).not.toHaveBeenCalled()
    teardown()
    warnSpy.mockRestore()
  })

  it('teardown clears the pending debounce timer (no late refresh)', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const refresh = vi.fn()
    const teardown = startLiveSubscription({ client, refresh, debounceMs: 500, devWarnMs: 0 })

    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
    })
    vi.advanceTimersByTime(100)
    teardown()
    vi.advanceTimersByTime(1000)

    expect(refresh).not.toHaveBeenCalled()
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
  })

  it('dev-mode 5s no-event warning fires when no events arrive', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const teardown = startLiveSubscription({
      client,
      refresh: () => {},
      debounceMs: 0,
      devWarnMs: 5000,
    })

    vi.advanceTimersByTime(5001)
    expect(warnSpy).toHaveBeenCalledOnce()
    expect(warnSpy.mock.calls[0]![0]).toMatch(/no SSE event in 5000ms/)

    teardown()
    warnSpy.mockRestore()
  })

  it('dev warning does NOT fire if an event arrives before the deadline', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const teardown = startLiveSubscription({
      client,
      refresh: () => {},
      debounceMs: 0,
      devWarnMs: 5000,
    })

    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(6000)

    expect(warnSpy).not.toHaveBeenCalled()
    teardown()
    warnSpy.mockRestore()
  })
})

// ---------------------------------------------------------------------------
// <BarkparkLive /> + <BarkparkLiveProvider />
// ---------------------------------------------------------------------------

describe('<BarkparkLive />', () => {
  it('throws synchronously in render when edge runtime is detected', () => {
    ;(globalThis as { EdgeRuntime?: string }).EdgeRuntime = 'edge-light'
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    expect(() => mount(<BarkparkLive client={client} devWarnMs={0} />)).toThrow(BarkparkEdgeRuntimeError)
  })

  it('mount → subscribe / event → debounced router.refresh() / unmount → unsubscribe', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)

    mount(<BarkparkLive client={client} debounceMs={500} devWarnMs={0} />)
    expect(client.listen).toHaveBeenCalledOnce()

    // Push a mutation event
    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })

    // Debounce window not yet elapsed
    expect(routerRefreshMock).not.toHaveBeenCalled()
    vi.advanceTimersByTime(500)
    expect(routerRefreshMock).toHaveBeenCalledOnce()

    // Unmount: subscription tears down (HMR-safe)
    unmount()
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
  })
  it('mounting on an idle dataset (welcome frame only) never calls router.refresh()', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)

    mount(<BarkparkLive client={client} debounceMs={500} devWarnMs={0} />)
    handle.push({ eventId: '', type: 'welcome' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(2000)
    expect(routerRefreshMock).not.toHaveBeenCalled()
  })
})

describe('<BarkparkLiveProvider />', () => {
  it('mounts a single BarkparkLive bound to the supplied client', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)

    mount(
      <BarkparkLiveProvider client={client} debounceMs={500} devWarnMs={0}>
        <span>app</span>
      </BarkparkLiveProvider>,
    )

    expect(client.listen).toHaveBeenCalledOnce()
    expect(container?.textContent).toBe('app')

    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(500)
    expect(routerRefreshMock).toHaveBeenCalledOnce()

    unmount()
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
  })
})

// ---------------------------------------------------------------------------
// pagehide / pageshow (back-forward cache)
// ---------------------------------------------------------------------------

// jsdom may lack a PageTransitionEvent constructor; the code reads only `persisted`.
function pageShow(persisted: boolean): Event {
  return Object.assign(new Event('pageshow'), { persisted })
}

describe('pagehide / pageshow', () => {
  it('pagehide closes the stream; beforeunload no longer does', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const teardown = startLiveSubscription({ client, refresh: () => {}, debounceMs: 0, devWarnMs: 0 })

    window.dispatchEvent(new Event('beforeunload'))
    expect(handle.unsubscribe).not.toHaveBeenCalled()
    window.dispatchEvent(new Event('pagehide'))
    expect(handle.unsubscribe).toHaveBeenCalledOnce()

    teardown()
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
  })

  it('after pagehide then pageshow {persisted: true}, it listens again and a mutation refreshes', async () => {
    const first = makeFakeListenHandle()
    const second = makeFakeListenHandle()
    const listen = vi.fn().mockReturnValueOnce(first).mockReturnValueOnce(second)
    const client = { listen } as unknown as BarkparkClient
    const refresh = vi.fn()
    const teardown = startLiveSubscription({
      client,
      refresh,
      debounceMs: 500,
      devWarnMs: 0,
      refreshOnFocus: false,
    })

    window.dispatchEvent(new Event('pagehide'))
    expect(first.unsubscribe).toHaveBeenCalledOnce()
    window.dispatchEvent(pageShow(true))
    expect(listen).toHaveBeenCalledTimes(2)

    second.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(500)
    expect(refresh).toHaveBeenCalledOnce()

    teardown()
    expect(second.unsubscribe).toHaveBeenCalledOnce()
  })

  it('a late event on the closed stream does not refresh', async () => {
    const first = makeFakeListenHandle()
    const second = makeFakeListenHandle()
    const listen = vi.fn().mockReturnValueOnce(first).mockReturnValueOnce(second)
    const refresh = vi.fn()
    const teardown = startLiveSubscription({
      client: { listen } as unknown as BarkparkClient,
      refresh,
      debounceMs: 500,
      devWarnMs: 0,
      refreshOnFocus: false,
    })

    window.dispatchEvent(new Event('pagehide'))
    window.dispatchEvent(pageShow(true))
    first.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(1000)
    expect(refresh).not.toHaveBeenCalled()

    teardown()
  })

  it('pageshow without persisted, or with a stream open, does not listen again', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const teardown = startLiveSubscription({ client, refresh: () => {}, debounceMs: 0, devWarnMs: 0 })

    window.dispatchEvent(pageShow(true))
    window.dispatchEvent(new Event('pagehide'))
    window.dispatchEvent(pageShow(false))
    expect(client.listen).toHaveBeenCalledOnce()

    teardown()
  })

  it('after teardown, pagehide and pageshow do nothing', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const teardown = startLiveSubscription({ client, refresh: () => {}, debounceMs: 0, devWarnMs: 0 })

    teardown()
    window.dispatchEvent(new Event('pagehide'))
    window.dispatchEvent(pageShow(true))
    expect(handle.unsubscribe).toHaveBeenCalledOnce()
    expect(client.listen).toHaveBeenCalledOnce()
  })
})

// ---------------------------------------------------------------------------
// refreshOnFocus + onError
// ---------------------------------------------------------------------------

describe('refreshOnFocus', () => {
  it('a focus event refreshes once after the debounce', () => {
    const handle = makeFakeListenHandle()
    const refresh = vi.fn()
    const teardown = startLiveSubscription({
      client: makeFakeClient(handle),
      refresh,
      debounceMs: 500,
      devWarnMs: 0,
    })

    window.dispatchEvent(new Event('focus'))
    document.dispatchEvent(new Event('visibilitychange'))
    vi.advanceTimersByTime(499)
    expect(refresh).not.toHaveBeenCalled()
    vi.advanceTimersByTime(2)
    expect(refresh).toHaveBeenCalledOnce()

    teardown()
  })

  it('refreshOnFocus false does not refresh on focus', () => {
    const handle = makeFakeListenHandle()
    const refresh = vi.fn()
    const teardown = startLiveSubscription({
      client: makeFakeClient(handle),
      refresh,
      debounceMs: 500,
      devWarnMs: 0,
      refreshOnFocus: false,
    })

    window.dispatchEvent(new Event('focus'))
    document.dispatchEvent(new Event('visibilitychange'))
    vi.advanceTimersByTime(1000)
    expect(refresh).not.toHaveBeenCalled()

    teardown()
  })

  it('teardown removes the focus and visibilitychange listeners', () => {
    const handle = makeFakeListenHandle()
    const refresh = vi.fn()
    const teardown = startLiveSubscription({
      client: makeFakeClient(handle),
      refresh,
      debounceMs: 500,
      devWarnMs: 0,
    })

    teardown()
    window.dispatchEvent(new Event('focus'))
    document.dispatchEvent(new Event('visibilitychange'))
    vi.advanceTimersByTime(1000)
    expect(refresh).not.toHaveBeenCalled()
  })

  it('<BarkparkLive /> refreshes the router on focus, and not after unmount', () => {
    const handle = makeFakeListenHandle()
    mount(<BarkparkLive client={makeFakeClient(handle)} debounceMs={500} devWarnMs={0} />)

    window.dispatchEvent(new Event('focus'))
    vi.advanceTimersByTime(500)
    expect(routerRefreshMock).toHaveBeenCalledOnce()

    unmount()
    window.dispatchEvent(new Event('focus'))
    vi.advanceTimersByTime(1000)
    expect(routerRefreshMock).toHaveBeenCalledOnce()
  })
})

function makeThrowingHandle(err: Error): AsyncIterable<ListenEvent> & { unsubscribe: () => void } {
  return {
    [Symbol.asyncIterator](): AsyncIterator<ListenEvent> {
      return { next: () => Promise.reject(err) }
    },
    unsubscribe: vi.fn(),
  }
}

describe('onError', () => {
  it('a throwing listen handle calls onError with the error', async () => {
    const err = new Error('stream died')
    const client = { listen: vi.fn(() => makeThrowingHandle(err)) } as unknown as BarkparkClient
    const onError = vi.fn()
    const teardown = startLiveSubscription({ client, refresh: () => {}, devWarnMs: 0, onError })

    await act(async () => {
      for (let i = 0; i < 5; i++) await Promise.resolve()
    })
    expect(onError).toHaveBeenCalledOnce()
    expect(onError).toHaveBeenCalledWith(err)

    teardown()
  })

  it('<BarkparkLiveProvider onError> receives the error from a dead stream', async () => {
    const err = new Error('stream died')
    const client = { listen: vi.fn(() => makeThrowingHandle(err)) } as unknown as BarkparkClient
    const onError = vi.fn()
    mount(<BarkparkLiveProvider client={client} devWarnMs={0} onError={onError} />)

    await act(async () => {
      for (let i = 0; i < 5; i++) await Promise.resolve()
    })
    expect(onError).toHaveBeenCalledWith(err)
  })
})

// ---------------------------------------------------------------------------
// HMR dispose teardown
// ---------------------------------------------------------------------------

describe('HMR dispose teardown', () => {
  it('registers teardown via globalThis.module.hot.dispose when present', () => {
    const hotDispose = vi.fn<(cb: () => void) => void>()
    ;(globalThis as unknown as { module: { hot: { dispose: typeof hotDispose } } }).module = {
      hot: { dispose: hotDispose },
    }
    try {
      const handle = makeFakeListenHandle()
      const client = makeFakeClient(handle)
      startLiveSubscription({ client, refresh: () => {}, debounceMs: 0, devWarnMs: 0 })

      expect(hotDispose).toHaveBeenCalledOnce()
      // Simulate the HMR runtime firing the dispose callback
      const cb = hotDispose.mock.calls[0]![0]
      cb()
      expect(handle.unsubscribe).toHaveBeenCalledOnce()
    } finally {
      delete (globalThis as { module?: unknown }).module
    }
  })
})

// ---------------------------------------------------------------------------
// type / filter / listenOptions
// ---------------------------------------------------------------------------

function rerender(node: React.ReactNode): void {
  act(() => {
    root!.render(node)
  })
}

describe('type, filter and listenOptions', () => {
  it('startLiveSubscription passes them to client.listen()', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const filter = [{ field: 'slug', op: 'eq' as const, value: 'hello' }]
    const teardown = startLiveSubscription({
      client,
      refresh: () => {},
      devWarnMs: 0,
      type: 'post',
      filter,
      listenOptions: { query: '*[_type == "post"]' },
    })
    expect(client.listen).toHaveBeenCalledExactlyOnceWith('post', filter, {
      query: '*[_type == "post"]',
    })
    teardown()
  })

  it('<BarkparkLive type="post" /> listens to post only', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    mount(<BarkparkLive client={client} devWarnMs={0} type="post" />)
    expect(client.listen).toHaveBeenCalledExactlyOnceWith('post', undefined, undefined)
  })

  // The mocked useRouter returns a new router object on every render, so this
  // also proves a new router reference does not reopen the stream.
  it('re-rendering with an equal inline filter and options keeps one stream', async () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const page = () => (
      <BarkparkLive
        client={client}
        devWarnMs={0}
        type="post"
        filter={[{ field: 'slug', op: 'eq', value: 'hello' }]}
        listenOptions={{ query: '*[_type == "post"]' }}
      />
    )
    mount(page())
    rerender(page())
    rerender(page())
    expect(client.listen).toHaveBeenCalledExactlyOnceWith(
      'post',
      [{ field: 'slug', op: 'eq', value: 'hello' }],
      { query: '*[_type == "post"]' },
    )
    expect(handle.unsubscribe).not.toHaveBeenCalled()

    // The kept stream still refreshes the router.
    handle.push({ eventId: '1', type: 'mutation' })
    await act(async () => {
      await Promise.resolve()
      await Promise.resolve()
    })
    vi.advanceTimersByTime(500)
    expect(routerRefreshMock).toHaveBeenCalledOnce()
  })

  it('a changed filter reopens the stream once, with the new filter', () => {
    const first = makeFakeListenHandle()
    const second = makeFakeListenHandle()
    const listen = vi.fn().mockReturnValueOnce(first).mockReturnValueOnce(second)
    const client = { listen } as unknown as BarkparkClient
    const page = (slug: string) => (
      <BarkparkLive
        client={client}
        devWarnMs={0}
        type="post"
        filter={[{ field: 'slug', op: 'eq', value: slug }]}
      />
    )
    mount(page('a'))
    rerender(page('b'))
    rerender(page('b'))
    expect(listen).toHaveBeenCalledTimes(2)
    expect(listen).toHaveBeenLastCalledWith(
      'post',
      [{ field: 'slug', op: 'eq', value: 'b' }],
      undefined,
    )
    expect(first.unsubscribe).toHaveBeenCalledOnce()
    expect(second.unsubscribe).not.toHaveBeenCalled()
  })

  it('a changed query in listenOptions reopens the stream once', () => {
    const first = makeFakeListenHandle()
    const second = makeFakeListenHandle()
    const listen = vi.fn().mockReturnValueOnce(first).mockReturnValueOnce(second)
    const client = { listen } as unknown as BarkparkClient
    const page = (query: string) => (
      <BarkparkLive client={client} devWarnMs={0} listenOptions={{ query }} />
    )
    mount(page('*[_type == "post"]'))
    rerender(page('*[_type == "page"]'))
    rerender(page('*[_type == "page"]'))
    expect(listen).toHaveBeenCalledTimes(2)
    expect(listen).toHaveBeenLastCalledWith(undefined, undefined, { query: '*[_type == "page"]' })
    expect(first.unsubscribe).toHaveBeenCalledOnce()
  })

  it('<BarkparkLiveProvider> passes them through and keeps one stream on re-render', () => {
    const handle = makeFakeListenHandle()
    const client = makeFakeClient(handle)
    const page = () => (
      <BarkparkLiveProvider
        client={client}
        devWarnMs={0}
        type="post"
        filter={[{ field: 'slug', op: 'eq', value: 'hello' }]}
      >
        <span>app</span>
      </BarkparkLiveProvider>
    )
    mount(page())
    rerender(page())
    expect(client.listen).toHaveBeenCalledExactlyOnceWith(
      'post',
      [{ field: 'slug', op: 'eq', value: 'hello' }],
      undefined,
    )
  })
})
