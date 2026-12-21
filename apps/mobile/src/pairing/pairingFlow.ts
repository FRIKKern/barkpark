// Pairing flow engine: start a pairing, hand the UI its code, then collect
// until the token arrives, the code dies, or the user cancels. Pure async
// logic with an injectable clock and sleep (the deviceFlow.ts pattern), so
// the tests drive ten minutes of polling in milliseconds.
//
// POLLING. The first collect waits the server's poll_interval. Each pending
// answer stretches the wait by 1.25×, up to 10 s: quick right after the code
// appears, when the user is most likely approving, and gentle after that.
//   429             → wait Retry-After (at least the current wait)
//   network or 5xx  → back off 2×, 4×, … up to 30 s, and keep going
//   any other error → stop: retrying it would only repeat it
// Every wait is cut short at the deadline and by cancel().
//
// THE SECRET is kept in the SecretStore (Keychain / Keystore) next to the
// pairing id while the pairing is live, so an app restart can pick the same
// code up again (resumePending). It is deleted on every ending: paired,
// expired, used, cancelled. It is never written anywhere else.
//
// A COLLECT IN FLIGHT when the loop stops. The server answers 201 once, so a
// token that arrives then must not be dropped. After detach() (the screen
// went away, the pairing is kept) it is kept with the pairing as `collected`,
// and the next resumePairing hands it over at once; that resume first waits
// for the detached loop to finish, so it never polls beside it. After a user
// cancel() the user chose to stop: the late answer is not taken, and the
// outcome is `cancelled`.
import { PairingApiError, type PairingClient } from '../api/pairing'
import { normalizeServerUrl } from '../cascade/knownServers'
import { getSecretStore } from '../state/secrets'
import { newPairingSecret, type RandomBytes } from './secret'

export const PENDING_PAIRING_KEY = 'barkpark.pairing.pending'
export const PENDING_BACKOFF_FACTOR = 1.25
export const MAX_PENDING_WAIT_MS = 10_000
export const MAX_ERROR_WAIT_MS = 30_000

export interface PendingPairing {
  server: string
  pairingId: string
  secret: string
  code: string
  /** Local epoch ms after which the code is dead. */
  deadline: number
  /** Seconds, as the server asked. */
  pollInterval: number
  /** A token that arrived after detach(), waiting for the resume. */
  collected?: Collected
}

interface Collected {
  token: string
  workspaceId: string
  permissions: string[]
}

export type PairingOutcome =
  | { kind: 'paired'; token: string; workspaceId: string; permissions: string[] }
  /** The ten minutes ran out before an approval. */
  | { kind: 'expired' }
  /** 410: the code was used already, expired, or locked. */
  | { kind: 'gone' }
  /** 404: the server does not recognise this pairing. */
  | { kind: 'unknown' }
  | { kind: 'cancelled' }
  /** An answer outside the contract that a retry would only repeat. */
  | { kind: 'failed'; status: number }

/** What the UI shows under the code while it waits. */
export type PairingProgress =
  | { kind: 'waiting' }
  | { kind: 'retrying'; reason: 'network' | 'rate_limited'; waitMs: number }

export interface PairingHandle {
  /** Code, deadline and server for the UI. The secret stays inside. */
  view: { server: string; code: string; deadline: number }
  /** Resolves with the ending. Never rejects. */
  outcome: Promise<PairingOutcome>
  cancel(): void
  /** Stop collecting but KEEP the pairing for a later resumePairing: the
   * screen went away without Cancel. Without this, the old loop would keep
   * polling beside the resumed one and could collect the token for a screen
   * that is gone. The outcome is `cancelled`. */
  detach(): void
}

export type StartPairingResult =
  | { kind: 'started'; handle: PairingHandle }
  | { kind: 'rate_limited'; retryAfterSeconds: number }

export interface FlowDeps {
  sleep?: (ms: number) => Promise<void>
  now?: () => number
  onProgress?: (progress: PairingProgress) => void
}

const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms))

/* ── the kept secret ────────────────────────────────────────────────────────── */

function savePending(pending: PendingPairing): void {
  try {
    getSecretStore().set(PENDING_PAIRING_KEY, JSON.stringify(pending))
  } catch {
    // Not kept across a restart; this run still holds it in memory.
  }
}

/** Drop the kept pairing. With an id, only when it is still that pairing: a
 * cancelled flow that ends late must not erase the one started after it. */
export function clearPendingPairing(pairingId?: string): void {
  try {
    const store = getSecretStore()
    if (pairingId !== undefined) {
      const raw = store.get(PENDING_PAIRING_KEY)
      if (raw === undefined) return
      let keptId: unknown
      try {
        keptId = (JSON.parse(raw) as { pairingId?: unknown }).pairingId
      } catch {
        keptId = undefined
      }
      if (keptId !== undefined && keptId !== pairingId) return
    }
    store.delete(PENDING_PAIRING_KEY)
  } catch {
    // nothing kept, nothing to clear
  }
}

function isCollected(v: unknown): v is Collected {
  if (typeof v !== 'object' || v === null) return false
  const c = v as Partial<Collected>
  return (
    typeof c.token === 'string' &&
    c.token !== '' &&
    typeof c.workspaceId === 'string' &&
    Array.isArray(c.permissions) &&
    c.permissions.every((p) => typeof p === 'string')
  )
}

/** The token kept for `pairingId` by a detached loop, if any. */
function keptCollected(pairingId: string): Collected | undefined {
  try {
    const raw = getSecretStore().get(PENDING_PAIRING_KEY)
    if (raw === undefined) return undefined
    const p = JSON.parse(raw) as Partial<PendingPairing>
    return p.pairingId === pairingId && isCollected(p.collected) ? p.collected : undefined
  } catch {
    return undefined
  }
}

/** A live pairing kept for `server`, or undefined. A dead or foreign one is dropped. */
export function loadPendingPairing(server: string, now: () => number = Date.now): PendingPairing | undefined {
  let raw: string | undefined
  try {
    raw = getSecretStore().get(PENDING_PAIRING_KEY)
  } catch {
    return undefined
  }
  if (raw === undefined) return undefined
  let p: Partial<PendingPairing>
  try {
    p = JSON.parse(raw) as Partial<PendingPairing>
  } catch {
    clearPendingPairing()
    return undefined
  }
  const valid =
    typeof p.server === 'string' &&
    typeof p.pairingId === 'string' &&
    typeof p.secret === 'string' &&
    typeof p.code === 'string' &&
    typeof p.deadline === 'number' &&
    typeof p.pollInterval === 'number' &&
    (p.collected === undefined || isCollected(p.collected))
  // A collected token outlives the code's ten minutes: keep it for the resume.
  if (!valid || (p.collected === undefined && (p.deadline as number) <= now())) {
    clearPendingPairing()
    return undefined
  }
  if (normalizeServerUrl(p.server as string) !== normalizeServerUrl(server)) return undefined
  return p as PendingPairing
}

/* ── the flow ───────────────────────────────────────────────────────────────── */

/** The running loop per pairing id, so a resume waits for a detached one. */
const runningLoops = new Map<string, Promise<unknown>>()

/** Start a new pairing against `server`. Transport failures and a missing
 * secure random source throw; a 429 is a result. */
export async function startPairing(
  opts: {
    client: PairingClient
    server: string
    deviceName: string
    random?: RandomBytes
  } & FlowDeps,
): Promise<StartPairingResult> {
  const now = opts.now ?? Date.now
  const secret = newPairingSecret(opts.random)
  const started = await opts.client.start(opts.deviceName, secret)
  if (started.kind === 'rate_limited') return started
  const pending: PendingPairing = {
    server: opts.server,
    pairingId: started.pairing.pairingId,
    secret,
    code: started.pairing.code,
    deadline: now() + started.pairing.ttlMs,
    pollInterval: started.pairing.pollInterval,
  }
  savePending(pending)
  return { kind: 'started', handle: resumePairing({ ...opts, pending }) }
}

/** Collect for a pairing that is already running (fresh, or kept across a restart). */
export function resumePairing(opts: { client: PairingClient; pending: PendingPairing } & FlowDeps): PairingHandle {
  const { client, pending } = opts
  const sleep = opts.sleep ?? defaultSleep
  const now = opts.now ?? Date.now
  const report = opts.onProgress ?? (() => {})

  let cancelled = false
  let detached = false
  let signalCancel: () => void = () => {}
  const cancelPromise = new Promise<void>((resolve) => {
    signalCancel = resolve
  })

  const baseMs = Math.max(1, pending.pollInterval) * 1000

  const paired = (c: Collected): PairingOutcome => ({
    kind: 'paired',
    token: c.token,
    workspaceId: c.workspaceId,
    permissions: c.permissions,
  })

  const run = async (previous: Promise<unknown> | undefined): Promise<PairingOutcome> => {
    // A detached loop on this pairing may still have a collect in flight;
    // its answer decides whether a token is already kept for us.
    if (previous !== undefined) await Promise.race([previous.catch(() => {}), cancelPromise])
    if (cancelled) return { kind: 'cancelled' }
    const kept = pending.collected ?? keptCollected(pending.pairingId)
    if (kept !== undefined) return paired(kept)

    let pendingWait = baseMs
    let wait = baseMs
    let failures = 0
    for (;;) {
      if (cancelled) return { kind: 'cancelled' }
      const left = pending.deadline - now()
      if (left <= 0) return { kind: 'expired' }
      await Promise.race([sleep(Math.min(wait, left)), cancelPromise])
      if (cancelled) return { kind: 'cancelled' }
      if (now() >= pending.deadline) return { kind: 'expired' }

      let result
      try {
        result = await client.collect(pending.pairingId, pending.secret)
      } catch (err) {
        if (err instanceof PairingApiError && err.status < 500) return { kind: 'failed', status: err.status }
        failures += 1
        wait = Math.min(baseMs * 2 ** failures, MAX_ERROR_WAIT_MS)
        report({ kind: 'retrying', reason: 'network', waitMs: wait })
        continue
      }
      failures = 0

      if (cancelled) {
        // Stopped while this collect was in flight. A token that came back
        // is kept for the resume after a detach, never dropped unseen; after
        // a user cancel it is not taken.
        if (detached && result.kind === 'collected') {
          savePending({
            ...pending,
            collected: { token: result.token, workspaceId: result.workspaceId, permissions: result.permissions },
          })
        }
        return { kind: 'cancelled' }
      }

      switch (result.kind) {
        case 'pending':
          pendingWait = Math.min(pendingWait * PENDING_BACKOFF_FACTOR, MAX_PENDING_WAIT_MS)
          wait = pendingWait
          report({ kind: 'waiting' })
          break
        case 'rate_limited':
          wait = Math.max(result.retryAfterSeconds * 1000, pendingWait)
          report({ kind: 'retrying', reason: 'rate_limited', waitMs: wait })
          break
        case 'collected':
          return paired(result)
        case 'gone':
          return { kind: 'gone' }
        case 'unknown':
          return { kind: 'unknown' }
      }
    }
  }

  const previous = runningLoops.get(pending.pairingId)
  const outcome = run(previous).then(
    (o) => {
      if (!(detached && o.kind === 'cancelled')) clearPendingPairing(pending.pairingId)
      return o
    },
    // run() only rejects on a bug (sleep or now throwing); never leave the
    // UI hanging on a promise that will not settle.
    () => {
      clearPendingPairing(pending.pairingId)
      return { kind: 'failed', status: 0 } as PairingOutcome
    },
  )
  runningLoops.set(pending.pairingId, outcome)
  void outcome.then(() => {
    if (runningLoops.get(pending.pairingId) === outcome) runningLoops.delete(pending.pairingId)
  })

  return {
    view: { server: pending.server, code: pending.code, deadline: pending.deadline },
    outcome,
    cancel() {
      cancelled = true
      signalCancel()
    },
    detach() {
      detached = true
      cancelled = true
      signalCancel()
    },
  }
}
