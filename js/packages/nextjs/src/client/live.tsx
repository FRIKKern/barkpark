'use client'
// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { createContext, useContext, useEffect, useRef, type JSX, type ReactNode } from 'react'
import { useRouter } from 'next/navigation'
import {
  BarkparkEdgeRuntimeError,
  detectEdgeRuntime,
  type BarkparkClient,
  type EdgeSignal,
  type ListenFilter,
  type ListenOptions,
} from '@barkpark/core'

const DEBOUNCE_MS = 500
const DEV_FIRST_EVENT_WARN_MS = 5000

/**
 * Edge-runtime detector. Re-exported from `@barkpark/core` — this package
 * deliberately keeps NO copy of its own.
 *
 * History (do not re-fork this): the local copy carried a third layer that
 * classified a runtime as "edge" from the ABSENCE of `process`:
 *
 * ```ts
 * if (typeof ReadableStream !== 'undefined' && typeof process === 'undefined') { ... }
 * ```
 *
 * Every modern browser satisfies both halves, so that layer fired on the single
 * most common runtime this module runs in — `assertNotEdge()` then threw
 * `BarkparkEdgeRuntimeError` synchronously during render and crashed the React
 * tree. It never bit under Next only because Next's client chunks inject
 * `next/dist/compiled/process` module-scoped into any module naming `process`,
 * which made the branch dead there and a false positive everywhere else
 * (Vite/Rollup/esbuild consumers, or the published ESM loaded directly).
 *
 * Core's detector does the same job by POSITIVE signal — `globalThis.EdgeRuntime`,
 * `process.env.NEXT_RUNTIME === 'edge'`, a `Cloudflare-Workers` user agent, or
 * `globalThis.WebSocketPair` — none of which a browser has. Absence of `process`
 * was never a sound proxy for workerd anyway: under `nodejs_compat`, workerd HAS
 * `process`.
 */
export { detectEdgeRuntime }
export type { EdgeSignal }

function assertNotEdge(): void {
  const detected: EdgeSignal = detectEdgeRuntime()
  if (detected !== null) {
    throw new BarkparkEdgeRuntimeError(
      `@barkpark/nextjs <BarkparkLive /> requires the Node.js runtime; detected ${detected}. Add 'export const runtime = "nodejs"' to your route segment.`,
    )
  }
}

const ClientContext = createContext<BarkparkClient | null>(null)

/**
 * Which documents the listen stream carries; passed to `client.listen(type, filter, listenOptions)`.
 * Leave all three out to refresh on any mutation in the dataset.
 */
export interface LiveScope {
  /** Only documents of this `_type`, e.g. `'post'`. */
  type?: string
  /** Equality filters on the document, as `client.listen()` takes them. */
  filter?: ListenFilter
  /** Further listen options, e.g. a GROQ `query` with `params`, or `ids`. */
  listenOptions?: ListenOptions
}

export interface BarkparkLiveProps extends LiveScope {
  /** Override the client provided via BarkparkLiveProvider. */
  client?: BarkparkClient
  /** Debounce window for router.refresh() in ms. Default 500. */
  debounceMs?: number
  /** Dev-only "no SSE event in N ms" warning. 0 disables. Default 5000. */
  devWarnMs?: number
  /** Refresh (debounced) when the tab regains focus or becomes visible. Default true. */
  refreshOnFocus?: boolean
  /** Called with the error when the listen stream dies; updates stop until remount. */
  onError?: (err: unknown) => void
}

/**
 * Mounts a server-sent-events subscription to the configured Barkpark client and
 * triggers a debounced `router.refresh()` on each mutation event (the welcome
 * frame sent on connect does not refresh). Renders nothing.
 *
 * Edge guard: throws synchronously in render AND inside the subscription when
 * `@barkpark/core`'s {@link detectEdgeRuntime} returns a signal. A plain browser
 * is NOT such a signal. Pair with `createBarkparkServer().defineLive`
 * so the client prop is pre-bound, or wrap in {@link BarkparkLiveProvider}.
 *
 * @param props — Optional overrides; the client must be provided here or via provider.
 * @returns `null` — this component renders nothing.
 * @throws {@link BarkparkEdgeRuntimeError} when mounted in an edge runtime.
 *
 * @example
 * // app/layout.tsx
 * import { BarkparkLive } from '@barkpark/nextjs/client'
 * import { client } from '@/lib/barkpark-client'
 *
 * export default function RootLayout({ children }) {
 *   return <html><body>{children}<BarkparkLive client={client} /></body></html>
 * }
 */
export function BarkparkLive(props: BarkparkLiveProps = {}): null {
  // Layer 1 of edge guard — fires synchronously during render so misuse fails loudly.
  assertNotEdge()

  const router = useRouter()
  const ctxClient = useContext(ClientContext)
  const client = props.client ?? ctxClient
  const debounceMs = props.debounceMs ?? DEBOUNCE_MS
  const devWarnMs = props.devWarnMs ?? DEV_FIRST_EVENT_WARN_MS
  const refreshOnFocus = props.refreshOnFocus ?? true
  const type = props.type
  // A ref, so an inline onError does not tear down and reopen the stream on every render.
  const onErrorRef = useRef(props.onError)
  // filter and listenOptions are read through refs and keyed by value, so an
  // inline `filter={[...]}` reopens the stream only when its contents change.
  const filterRef = useRef(props.filter)
  const listenOptionsRef = useRef(props.listenOptions)
  const filterKey = valueKey(props.filter)
  const listenOptionsKey = valueKey(props.listenOptions)
  useEffect(() => {
    onErrorRef.current = props.onError
    filterRef.current = props.filter
    listenOptionsRef.current = props.listenOptions
  })

  useEffect(() => {
    if (client === null) return undefined
    const opts: StartLiveOpts = {
      client,
      refresh: () => {
        router.refresh()
      },
      debounceMs,
      devWarnMs,
      refreshOnFocus,
      onError: (err) => {
        if (onErrorRef.current !== undefined) onErrorRef.current(err)
        else warnTerminated(err)
      },
    }
    if (type !== undefined) opts.type = type
    if (filterRef.current !== undefined) opts.filter = filterRef.current
    if (listenOptionsRef.current !== undefined) opts.listenOptions = listenOptionsRef.current
    return startLiveSubscription(opts)
  }, [client, router, debounceMs, devWarnMs, refreshOnFocus, type, filterKey, listenOptionsKey])

  return null
}

export interface BarkparkLiveProviderProps extends LiveScope {
  client: BarkparkClient
  children?: ReactNode
  debounceMs?: number
  devWarnMs?: number
  refreshOnFocus?: boolean
  onError?: (err: unknown) => void
}

/**
 * Wraps the tree in a BarkparkClient context and mounts a single
 * `<BarkparkLive />`. `useEffect` cleanup tears down the SSE subscription so
 * HMR / route changes do not leak connections.
 *
 * @param props — {@link BarkparkLiveProviderProps}; `client` required.
 *
 * @example
 * // app/layout.tsx
 * import { BarkparkLiveProvider } from '@barkpark/nextjs/client'
 * import { client } from '@/lib/barkpark-client'
 *
 * export default function RootLayout({ children }) {
 *   return (
 *     <html><body>
 *       <BarkparkLiveProvider client={client} debounceMs={750}>
 *         {children}
 *       </BarkparkLiveProvider>
 *     </body></html>
 *   )
 * }
 */
export function BarkparkLiveProvider(props: BarkparkLiveProviderProps): JSX.Element {
  const liveProps: BarkparkLiveProps = { client: props.client }
  if (props.debounceMs !== undefined) liveProps.debounceMs = props.debounceMs
  if (props.devWarnMs !== undefined) liveProps.devWarnMs = props.devWarnMs
  if (props.refreshOnFocus !== undefined) liveProps.refreshOnFocus = props.refreshOnFocus
  if (props.onError !== undefined) liveProps.onError = props.onError
  if (props.type !== undefined) liveProps.type = props.type
  if (props.filter !== undefined) liveProps.filter = props.filter
  if (props.listenOptions !== undefined) liveProps.listenOptions = props.listenOptions
  return (
    <ClientContext.Provider value={props.client}>
      <BarkparkLive {...liveProps} />
      {props.children}
    </ClientContext.Provider>
  )
}

export interface StartLiveOpts extends LiveScope {
  client: BarkparkClient
  refresh: () => void
  debounceMs?: number
  devWarnMs?: number
  /** Default true: window `focus`, or `visibilitychange` to visible, schedules a refresh. */
  refreshOnFocus?: boolean
  /** Receives the error that ended the listen loop. Without it, development builds warn. */
  onError?: (err: unknown) => void
}

// A dependency key for an array or object prop: its JSON when it has one, else the value itself.
function valueKey(value: unknown): unknown {
  if (value === undefined) return undefined
  try {
    return JSON.stringify(value)
  } catch {
    return value
  }
}

function isProductionEnv(): boolean {
  return (
    typeof process !== 'undefined' &&
    (process as { env?: Record<string, string | undefined> }).env?.NODE_ENV === 'production'
  )
}

function warnTerminated(err: unknown): void {
  if (!isProductionEnv()) {
    console.warn('@barkpark/nextjs <BarkparkLive /> SSE subscription terminated:', err)
  }
}

type HotApi = { dispose?: (cb: () => void) => void }

function getHotApi(): HotApi | undefined {
  try {
    const meta = import.meta as unknown as { hot?: HotApi }
    if (meta?.hot !== undefined) return meta.hot
  } catch {
    /* noop */
  }
  try {
    const m = (globalThis as unknown as { module?: { hot?: HotApi } }).module
    if (m?.hot !== undefined) return m.hot
  } catch {
    /* noop */
  }
  return undefined
}

/**
 * Pure SSE subscription helper — returned teardown clears timers and calls handle.unsubscribe().
 * Exported (no React deps) so unit tests can drive it directly.
 *
 * Layer 2 of the edge guard — duplicate of the render-time check so callers wiring this
 * directly (e.g. from a non-React surface) are also protected.
 *
 * Teardown triggers: caller invokes returned fn, HMR dispose fires.
 * `pagehide` only closes the stream: a page kept in the back-forward cache
 * comes back with `pageshow` (`persisted: true`), which opens a new one, since
 * React does not re-run the effect for a restored page. (It used `beforeunload`,
 * which also fires before a page enters that cache, so Back returned a page
 * with a closed stream.)
 * Core's client.listen() owns exponential-backoff reconnect, so this layer
 * only coordinates React/lifecycle teardown.
 */
export function startLiveSubscription(opts: StartLiveOpts): () => void {
  assertNotEdge()
  const debounceMs = opts.debounceMs ?? DEBOUNCE_MS
  const devWarnMs = opts.devWarnMs ?? DEV_FIRST_EVENT_WARN_MS
  const refreshOnFocus = opts.refreshOnFocus ?? true
  const hasWindow = typeof window !== 'undefined' && typeof window.addEventListener === 'function'
  const hasDocument =
    typeof document !== 'undefined' && typeof document.addEventListener === 'function'

  let disposed = false
  let firstEventReceived = false
  let timerId: ReturnType<typeof setTimeout> | null = null
  let warnTimerId: ReturnType<typeof setTimeout> | null = null
  let handle: ReturnType<BarkparkClient['listen']> | null = null
  // Bumped on every close, so a closed stream's consumer loop stops acting.
  let generation = 0

  const scheduleRefresh = (): void => {
    if (timerId !== null) clearTimeout(timerId)
    timerId = setTimeout(() => {
      timerId = null
      if (!disposed) opts.refresh()
    }, debounceMs)
  }

  // Returning to the tab may have missed events (a sleeping laptop, a throttled
  // background tab), so it refreshes. focus and visibilitychange often fire
  // together; the debounce turns them into one refresh.
  const onFocus = (): void => {
    if (disposed) return
    if (hasDocument && document.visibilityState === 'hidden') return
    scheduleRefresh()
  }

  // Fire-and-forget consumer loop: errors are handled INSIDE (the catch
  // below), so the promise is deliberately unawaited — `void` marks that
  // intent for the linter. Any event proves the stream is alive (it silences
  // the dev warning), but only a mutation bumps the debounce window: the
  // server sends a welcome frame on every connect, and refreshing on it
  // would cost a wasted server render on each page load and reconnect.
  const openStream = (): void => {
    const current = opts.client.listen(opts.type, opts.filter, opts.listenOptions)
    handle = current
    const gen = generation
    void (async () => {
      try {
        for await (const evt of current) {
          if (disposed || gen !== generation) return
          firstEventReceived = true
          if (evt.type !== 'mutation') continue
          scheduleRefresh()
        }
      } catch (e) {
        if (disposed || gen !== generation) return
        // A dead stream is reported in production too, so the page can say so.
        if (opts.onError !== undefined) opts.onError(e)
        else warnTerminated(e)
      }
    })()
  }

  const closeStream = (): void => {
    generation += 1
    if (timerId !== null) {
      clearTimeout(timerId)
      timerId = null
    }
    if (warnTimerId !== null) {
      clearTimeout(warnTimerId)
      warnTimerId = null
    }
    if (handle !== null) {
      handle.unsubscribe()
      handle = null
    }
  }

  const onPageHide = (): void => {
    if (!disposed) closeStream()
  }

  const onPageShow = (e: PageTransitionEvent): void => {
    if (disposed || !e.persisted || handle !== null) return
    openStream()
  }

  const teardown = (): void => {
    if (disposed) return
    disposed = true
    closeStream()
    if (hasWindow) {
      window.removeEventListener('pagehide', onPageHide)
      window.removeEventListener('pageshow', onPageShow)
      window.removeEventListener('focus', onFocus)
    }
    if (hasDocument) document.removeEventListener('visibilitychange', onFocus)
  }

  openStream()

  if (devWarnMs > 0 && !isProductionEnv()) {
    warnTimerId = setTimeout(() => {
      if (!firstEventReceived && !disposed) {
        console.warn(
          `@barkpark/nextjs <BarkparkLive /> received no SSE event in ${devWarnMs}ms — verify Phoenix /v1/data/listen, dataset, and CORS.`,
        )
      }
    }, devWarnMs)
  }

  if (hasWindow) {
    window.addEventListener('pagehide', onPageHide)
    window.addEventListener('pageshow', onPageShow)
    if (refreshOnFocus) window.addEventListener('focus', onFocus)
  }
  if (refreshOnFocus && hasDocument) document.addEventListener('visibilitychange', onFocus)

  const hot = getHotApi()
  if (hot?.dispose !== undefined) {
    hot.dispose(teardown)
  }

  return teardown
}
