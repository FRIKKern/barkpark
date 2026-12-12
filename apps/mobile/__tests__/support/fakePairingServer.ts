// A stateful stand-in for the instance's pairing routes (barkpark #36535,
// BarkparkWeb.AppPairingController), served through an injected fetch:
//
//   POST /v1/auth/app-pairings              201 {pairing_id, code, expires_at, poll_interval}
//   POST /v1/auth/app-pairings/:id/collect  202 pending · 201 {token,…} once · 410 · 404
//
// Same rules as the server: ten minutes from start, one collect wins, a wrong
// secret is a 404, an expired or collected pairing is a 410. Faults are queued
// per route (429 with Retry-After, a thrown network error, a 5xx) so a test
// states exactly which answer it wants and when.

export type Fault =
  | { kind: 'rate_limited'; retryAfter: number }
  | { kind: 'network' }
  | { kind: 'status'; status: number }

interface Row {
  id: string
  code: string
  secret: string
  deviceName: string
  expiresAt: number
  status: 'pending' | 'approved' | 'collected'
}

const TTL_MS = 10 * 60 * 1000

/** The instance's timestamp shape: microseconds, "2026-12-11T12:10:00.000456Z". */
export const isoMicro = (ms: number): string => new Date(ms).toISOString().replace(/Z$/, '456Z')

export class FakePairingServer {
  readonly base: string
  /** The server's clock. Defaults to the same clock the test drives. */
  serverNow: () => number
  readonly rows = new Map<string, Row>()
  readonly calls: { path: string; body: Record<string, unknown> }[] = []
  readonly startFaults: Fault[] = []
  readonly collectFaults: Fault[] = []
  minted = 0
  /** Send a Date header (a proxy may strip it). */
  sendDate = true
  private seq = 0

  constructor(base: string, serverNow: () => number) {
    this.base = base
    this.serverNow = serverNow
  }

  approve(code: string): void {
    for (const row of this.rows.values()) {
      if (row.code === code && row.status === 'pending' && this.serverNow() < row.expiresAt) {
        row.status = 'approved'
        return
      }
    }
    throw new Error(`no pending pairing with code ${code}`)
  }

  readonly fetch = (async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
    const url = String(input)
    if (!url.startsWith(`${this.base}/v1/auth/app-pairings`)) throw new Error(`unexpected url ${url}`)
    if (init?.method !== 'POST') throw new Error('pairing routes are POST only')
    const path = url.slice(this.base.length)
    const body = JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>
    this.calls.push({ path, body })

    const isCollect = path.endsWith('/collect')
    const fault = (isCollect ? this.collectFaults : this.startFaults).shift()
    if (fault?.kind === 'network') throw new TypeError('Network request failed')
    if (fault?.kind === 'rate_limited') {
      return this.json(
        429,
        { error: { code: 'rate_limited', message: 'slow down', details: { retry_after: fault.retryAfter } } },
        { 'retry-after': String(fault.retryAfter) },
      )
    }
    if (fault?.kind === 'status') return this.json(fault.status, { error: { code: 'boom', message: 'x' } })

    return isCollect ? this.collect(path, body) : this.start(body)
  }) as typeof fetch

  private start(body: Record<string, unknown>): Response {
    const secret = body.secret
    if (typeof body.device_name !== 'string' || body.device_name === '') {
      return this.json(422, { error: { code: 'unprocessable', message: 'device_name' } })
    }
    if (typeof secret !== 'string' || secret.length < 32 || secret.length > 512) {
      return this.json(422, { error: { code: 'unprocessable', message: 'secret' } })
    }
    this.seq += 1
    const id = `pairing-${this.seq}`
    const code = `ABCD-EF${String(this.seq).padStart(2, '0')}`
    const expiresAt = this.serverNow() + TTL_MS
    this.rows.set(id, { id, code, secret, deviceName: body.device_name, expiresAt, status: 'pending' })
    return this.json(201, {
      pairing_id: id,
      code,
      expires_at: isoMicro(expiresAt),
      poll_interval: 3,
    })
  }

  private collect(path: string, body: Record<string, unknown>): Response {
    const id = decodeURIComponent(path.split('/')[4] ?? '')
    const row = this.rows.get(id)
    if (row === undefined || row.secret !== body.secret) {
      return this.json(404, { error: { code: 'not_found', message: 'not found' } })
    }
    if (row.status === 'collected' || this.serverNow() >= row.expiresAt) {
      return this.json(410, {
        error: { code: 'pairing_expired', message: 'this pairing has expired or was already used; start a new one' },
      })
    }
    if (row.status === 'pending') return this.json(202, { status: 'pending' })
    row.status = 'collected'
    this.minted += 1
    return this.json(201, {
      token: `bpapp_minted_${this.minted}`,
      workspace_id: 'ws-1',
      permissions: ['read', 'write', 'chat'],
      expires_at: isoMicro(this.serverNow() + 90 * 24 * 3600 * 1000),
    })
  }

  private json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
    const date = this.sendDate ? { date: new Date(this.serverNow()).toUTCString() } : {}
    const h = new Map<string, string>(Object.entries({ ...headers, ...date }))
    return {
      status,
      ok: status >= 200 && status < 300,
      headers: { get: (name: string) => h.get(name.toLowerCase()) ?? null },
      json: async () => body,
    } as unknown as Response
  }
}
