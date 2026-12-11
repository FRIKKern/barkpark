// Pairing with a code approved in Studio: the instance routes, no bearer.
//
//   POST /v1/auth/app-pairings              {device_name, secret}
//        201 {pairing_id, code, expires_at, poll_interval}
//   POST /v1/auth/app-pairings/:id/collect  {secret}
//        202 {status: "pending"} until approved
//        201 {token, workspace_id, permissions, expires_at} exactly once
//        410 pairing_expired after that, or once expired or locked
//        404 for an unknown id or a wrong secret
//
// Every expected answer is a RESULT. Only a transport failure (fetch threw)
// or an answer outside the contract throws, as PairingApiError; the flow
// (src/pairing/pairingFlow.ts) decides which of those it retries.
//
// The token appears in one place: the `collected` result. Nothing here logs,
// and PairingApiError messages carry status and code only, never a body.

export class PairingApiError extends Error {
  readonly status: number
  readonly code: string

  constructor(message: string, status: number, code: string) {
    super(message)
    this.name = 'PairingApiError'
    this.status = status
    this.code = code
  }
}

export interface PairingStarted {
  pairingId: string
  /** Display form, e.g. "ABCD-EFGH". */
  code: string
  /** The server's expires_at, as sent. */
  expiresAt: string
  /** Milliseconds from now until the server stops accepting this pairing,
   * measured on the SERVER's clock when it sent a Date header, so a phone
   * clock that is off does not shorten or stretch the wait. */
  ttlMs: number
  /** Seconds between collects, as the server asks. */
  pollInterval: number
}

export type StartResult =
  | { kind: 'started'; pairing: PairingStarted }
  | { kind: 'rate_limited'; retryAfterSeconds: number }

export type CollectResult =
  | { kind: 'pending' }
  | { kind: 'collected'; token: string; workspaceId: string; permissions: string[]; expiresAt: string }
  /** 410: used once already, expired, or locked. Start again. */
  | { kind: 'gone' }
  /** 404: the server does not know this pairing with this secret. Start again. */
  | { kind: 'unknown' }
  | { kind: 'rate_limited'; retryAfterSeconds: number }

export interface PairingClient {
  start(deviceName: string, secret: string): Promise<StartResult>
  collect(pairingId: string, secret: string): Promise<CollectResult>
}

/** The whole flow lives ten minutes on the server; never trust more. */
export const PAIRING_TTL_MAX_MS = 10 * 60 * 1000
const DEFAULT_RETRY_AFTER_SECONDS = 60

const str = (v: unknown): string => (typeof v === 'string' ? v : '')

function errorCode(body: unknown): string {
  if (typeof body !== 'object' || body === null) return ''
  const err = (body as { error?: unknown }).error
  if (typeof err === 'string') return err
  if (typeof err === 'object' && err !== null) return str((err as { code?: unknown }).code)
  return ''
}

/** Retry-After in seconds: the header first, then error.details.retry_after. */
export function retryAfterSeconds(header: string | null, body: unknown): number {
  const fromHeader = Number.parseInt((header ?? '').trim(), 10)
  if (Number.isFinite(fromHeader) && fromHeader > 0) return fromHeader
  if (typeof body === 'object' && body !== null) {
    const err = (body as { error?: { details?: { retry_after?: unknown } } }).error
    const n = err?.details?.retry_after
    if (typeof n === 'number' && Number.isFinite(n) && n > 0) return n
  }
  return DEFAULT_RETRY_AFTER_SECONDS
}

/** Time left on the server's clock; falls back to the phone's, capped at the TTL. */
export function remainingMs(expiresAt: string, serverDate: string | null, localNow: number): number {
  const expires = Date.parse(expiresAt)
  if (!Number.isFinite(expires)) return PAIRING_TTL_MAX_MS
  const serverNow = serverDate ? Date.parse(serverDate) : Number.NaN
  const left = expires - (Number.isFinite(serverNow) ? serverNow : localNow)
  return Math.max(0, Math.min(left, PAIRING_TTL_MAX_MS))
}

export function createPairingClient(config: {
  server: string
  fetch?: typeof fetch
  now?: () => number
}): PairingClient {
  const base = `${config.server.trim().replace(/\/+$/, '')}/v1/auth/app-pairings`
  const fetchImpl = config.fetch ?? fetch
  const now = config.now ?? Date.now

  async function post(path: string, body: unknown) {
    const res = await fetchImpl(`${base}${path}`, {
      method: 'POST',
      headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    })
    let parsed: unknown
    try {
      parsed = await res.json()
    } catch {
      parsed = undefined
    }
    return { res, body: parsed }
  }

  return {
    async start(deviceName, secret) {
      const { res, body } = await post('', { device_name: deviceName, secret })
      if (res.status === 201) {
        const b = (body ?? {}) as Record<string, unknown>
        const pairingId = str(b.pairing_id)
        const code = str(b.code)
        if (pairingId === '' || code === '') {
          throw new PairingApiError('pairing start: 201 without pairing_id or code', 201, '')
        }
        const expiresAt = str(b.expires_at)
        const interval = typeof b.poll_interval === 'number' && b.poll_interval > 0 ? b.poll_interval : 3
        return {
          kind: 'started',
          pairing: {
            pairingId,
            code,
            expiresAt,
            ttlMs: remainingMs(expiresAt, res.headers.get('date'), now()),
            pollInterval: interval,
          },
        }
      }
      if (res.status === 429) {
        return { kind: 'rate_limited', retryAfterSeconds: retryAfterSeconds(res.headers.get('retry-after'), body) }
      }
      const code = errorCode(body)
      throw new PairingApiError(`pairing start: ${code || `http ${res.status}`}`, res.status, code)
    },

    async collect(pairingId, secret) {
      const { res, body } = await post(`/${encodeURIComponent(pairingId)}/collect`, { secret })
      switch (res.status) {
        case 202:
          return { kind: 'pending' }
        case 201: {
          const b = (body ?? {}) as Record<string, unknown>
          const token = str(b.token)
          if (token === '') throw new PairingApiError('pairing collect: 201 without a token', 201, '')
          const permissions = Array.isArray(b.permissions) ? b.permissions.filter((p) => typeof p === 'string') : []
          return {
            kind: 'collected',
            token,
            workspaceId: str(b.workspace_id),
            permissions,
            expiresAt: str(b.expires_at),
          }
        }
        case 410:
          return { kind: 'gone' }
        case 404:
          return { kind: 'unknown' }
        case 429:
          return { kind: 'rate_limited', retryAfterSeconds: retryAfterSeconds(res.headers.get('retry-after'), body) }
      }
      const code = errorCode(body)
      throw new PairingApiError(`pairing collect: ${code || `http ${res.status}`}`, res.status, code)
    },
  }
}
