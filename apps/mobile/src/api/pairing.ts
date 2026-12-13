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
   * measured on the SERVER's clock (its Date header), so a phone clock that
   * is off does not shorten or stretch the wait. No usable Date header: the
   * full ten minutes. */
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

// Timestamps are parsed here, not by Date.parse: the instance sends
// microseconds ("2026-12-11T12:10:00.123456Z"), and more than three fraction
// digits is outside the ECMAScript date format, so each engine (Hermes on the
// phone, V8 under jest) may read it its own way or not at all.
const ISO_UTC =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d+))?)?(Z|[+-]\d{2}:?\d{2})$/i
const HTTP_DATE = /^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$/
const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec']

function utc(y: number, mo: number, d: number, h: number, mi: number, sec: number, ms: number): number {
  if (mo < 0 || mo > 11 || h > 23 || mi > 59 || sec > 59) return Number.NaN
  const t = Date.UTC(y, mo, d, h, mi, sec, ms)
  // Date.UTC rolls 31 February over into March; a real timestamp never needs that.
  return new Date(t).getUTCDate() === d ? t : Number.NaN
}

/** Epoch ms from an ISO 8601 timestamp with any number of fraction digits
 * (truncated to milliseconds) and a Z or ±hh:mm offset; NaN otherwise. */
export function parseIsoTimestamp(value: string): number {
  const m = ISO_UTC.exec(value.trim())
  if (m === null) return Number.NaN
  const [, y, mo, d, h, mi, sec = '0', frac = '', zone = 'Z'] = m
  const ms = Number((frac + '000').slice(0, 3))
  const t = utc(Number(y), Number(mo) - 1, Number(d), Number(h), Number(mi), Number(sec), ms)
  if (zone.toUpperCase() === 'Z') return t
  const sign = zone[0] === '-' ? -1 : 1
  const digits = zone.slice(1).replace(':', '')
  const offsetMin = Number(digits.slice(0, 2)) * 60 + Number(digits.slice(2, 4))
  return t - sign * offsetMin * 60_000
}

/** Epoch ms from an HTTP Date header (IMF-fixdate, "Fri, 11 Dec 2026 12:00:00 GMT"); NaN otherwise. */
export function parseHttpDate(value: string): number {
  const m = HTTP_DATE.exec(value.trim())
  if (m === null) return Number.NaN
  const [, d, mon = '', y, h, mi, sec] = m
  const mo = MONTHS.indexOf(mon.toLowerCase())
  if (mo < 0) return Number.NaN
  return utc(Number(y), mo, Number(d), Number(h), Number(mi), Number(sec), 0)
}

/** Time left on the SERVER's clock: expires_at minus the response's own Date.
 * Without a usable Date header the phone's clock is not consulted (one that
 * runs fast would show "expired" at once): the pairing gets its full
 * lifetime, and the server's 410 still ends it on time. Capped at the TTL. */
export function remainingMs(expiresAt: string, serverDate: string | null): number {
  const expires = parseIsoTimestamp(expiresAt)
  const serverNow = serverDate ? parseHttpDate(serverDate) : Number.NaN
  if (!Number.isFinite(expires) || !Number.isFinite(serverNow)) return PAIRING_TTL_MAX_MS
  return Math.max(0, Math.min(expires - serverNow, PAIRING_TTL_MAX_MS))
}

export function createPairingClient(config: { server: string; fetch?: typeof fetch }): PairingClient {
  const base = `${config.server.trim().replace(/\/+$/, '')}/v1/auth/app-pairings`
  const fetchImpl = config.fetch ?? fetch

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
            ttlMs: remainingMs(expiresAt, res.headers.get('date')),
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
