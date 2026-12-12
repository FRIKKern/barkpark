// Pairing with a code approved in Studio, driven end to end against a mocked
// instance (support/fakePairingServer.ts, the #36535 contract) on a fake
// clock: start, the poll schedule, approval, the one 201, expiry, a reused
// code, 429 on both routes, network errors, cancel, and the kept secret.
import {
  createPairingClient,
  parseHttpDate,
  parseIsoTimestamp,
  remainingMs,
  retryAfterSeconds,
} from '../src/api/pairing'
import {
  MAX_ERROR_WAIT_MS,
  MAX_PENDING_WAIT_MS,
  PENDING_PAIRING_KEY,
  loadPendingPairing,
  resumePairing,
  startPairing,
  type PairingHandle,
  type PairingProgress,
} from '../src/pairing/pairingFlow'
import { NoSecureRandomError, SECRET_BYTES, base64Url, newPairingSecret } from '../src/pairing/secret'
import { setSecretStoreForTesting, type SecretStore } from '../src/state/secrets'
import { FakePairingServer, isoMicro } from './support/fakePairingServer'

const SERVER = 'https://bp.example'
const T0 = Date.UTC(2026, 11, 11, 12, 0, 0)

/** A durable in-memory SecretStore that records every write. */
class RecordingStore implements SecretStore {
  readonly durable = true
  readonly map = new Map<string, string>()
  readonly writes: string[] = []
  get(key: string) {
    return this.map.get(key)
  }
  set(key: string, value: string) {
    this.writes.push(key)
    this.map.set(key, value)
  }
  delete(key: string) {
    this.map.delete(key)
  }
}

let clock: number
let waits: number[]
let server: FakePairingServer
let store: RecordingStore
let progress: PairingProgress[]
/** Runs after each fake sleep, with the clock already advanced. */
let onWake: (() => void) | undefined

const now = () => clock
const sleep = async (ms: number) => {
  waits.push(ms)
  clock += ms
  onWake?.()
}
const seededRandom = (n: number) => Uint8Array.from({ length: n }, (_, i) => (i * 37 + 11) % 256)

function client() {
  return createPairingClient({ server: SERVER, fetch: server.fetch })
}

async function start(): Promise<PairingHandle> {
  const res = await startPairing({
    client: client(),
    server: SERVER,
    deviceName: 'Barkpark app (iPhone)',
    random: seededRandom,
    sleep,
    now,
    onProgress: (p) => progress.push(p),
  })
  if (res.kind !== 'started') throw new Error(`expected started, got ${res.kind}`)
  return res.handle
}

/** A client whose collects wait at a gate: inFlight() resolves once one is
 * out, release() lets it reach the server. Later collects pass straight through. */
function gateCollects() {
  let open = false
  let release: () => void = () => {}
  let signalOut: () => void = () => {}
  const out = new Promise<void>((resolve) => (signalOut = resolve))
  const opened = new Promise<void>((resolve) => (release = resolve))
  const gated = (async (input: RequestInfo | URL, init?: RequestInit) => {
    if (!open && String(input).endsWith('/collect')) {
      signalOut()
      await opened
      open = true
    }
    return server.fetch(input, init)
  }) as typeof fetch
  return {
    client: createPairingClient({ server: SERVER, fetch: gated }),
    inFlight: () => out,
    release: () => release(),
  }
}

beforeEach(() => {
  clock = T0
  waits = []
  progress = []
  onWake = undefined
  server = new FakePairingServer(SERVER, now)
  store = new RecordingStore()
  setSecretStoreForTesting(store)
})

afterAll(() => setSecretStoreForTesting(undefined))

describe('the full flow', () => {
  it('starts, polls with backoff while pending, and collects the token exactly once', async () => {
    const logs = jest.spyOn(console, 'log').mockImplementation(() => {})
    const warns = jest.spyOn(console, 'warn').mockImplementation(() => {})
    const errors = jest.spyOn(console, 'error').mockImplementation(() => {})

    const handle = await start()
    expect(handle.view.code).toBe('ABCD-EF01')
    expect(handle.view.deadline).toBe(T0 + 10 * 60 * 1000)

    // The secret: 32 random bytes, base64url, the same one on start and on every collect.
    const startBody = server.calls[0]?.body ?? {}
    expect(startBody.device_name).toBe('Barkpark app (iPhone)')
    expect(startBody.secret).toBe(base64Url(seededRandom(SECRET_BYTES)))
    expect(String(startBody.secret)).toHaveLength(43)

    // Kept in the SecretStore while live.
    expect(JSON.parse(store.map.get(PENDING_PAIRING_KEY) ?? '{}')).toMatchObject({
      server: SERVER,
      pairingId: 'pairing-1',
      code: 'ABCD-EF01',
      secret: startBody.secret,
    })

    // Approve in "Studio" after the sixth collect.
    onWake = () => {
      if (server.calls.length === 7) server.approve('ABCD-EF01')
    }
    const outcome = await handle.outcome
    expect(outcome).toEqual({
      kind: 'paired',
      token: 'bpapp_minted_1',
      workspaceId: 'ws-1',
      permissions: ['read', 'write', 'chat'],
    })

    // 3 s first, then ×1.25 per pending answer, capped at 10 s.
    expect(waits).toEqual([3000, 3750, 4687.5, 5859.375, 7324.21875, 9155.2734375, 10000])
    expect(waits.every((w) => w <= MAX_PENDING_WAIT_MS)).toBe(true)
    for (const call of server.calls.slice(1)) {
      expect(call.path).toBe('/v1/auth/app-pairings/pairing-1/collect')
      expect(call.body).toEqual({ secret: startBody.secret })
    }
    expect(progress.every((p) => p.kind === 'waiting')).toBe(true)

    // The secret is gone once paired, and the token was never stored or logged here.
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
    expect([...store.map.values()].join(' ')).not.toContain('bpapp_')
    expect(logs).not.toHaveBeenCalled()
    expect(warns).not.toHaveBeenCalled()
    expect(errors).not.toHaveBeenCalled()
    logs.mockRestore()
    warns.mockRestore()
    errors.mockRestore()
  })

  it('measures the ten minutes on the server clock when the phone clock is off', async () => {
    server.serverNow = () => clock - 5 * 60 * 1000 // phone runs five minutes fast
    const handle = await start()
    expect(handle.view.deadline).toBe(T0 + 10 * 60 * 1000)
    handle.cancel()
    await handle.outcome
  })

  it('without a Date header, a phone clock 15 minutes fast still gets the full ten minutes', async () => {
    server.sendDate = false
    server.serverNow = () => clock - 15 * 60 * 1000
    onWake = () => {
      if (waits.length === 2) server.approve('ABCD-EF01')
    }
    const handle = await start()
    expect(handle.view.deadline).toBe(T0 + 10 * 60 * 1000)
    expect(await handle.outcome).toEqual({
      kind: 'paired',
      token: 'bpapp_minted_1',
      workspaceId: 'ws-1',
      permissions: ['read', 'write', 'chat'],
    })
  })
})

describe('endings', () => {
  it('expires after ten minutes without approval, and the last wait stops at the deadline', async () => {
    const handle = await start()
    const outcome = await handle.outcome
    expect(outcome).toEqual({ kind: 'expired' })
    expect(clock).toBe(handle.view.deadline)
    const total = waits.reduce((a, b) => a + b, 0)
    expect(total).toBe(10 * 60 * 1000)
    // About one collect every ten seconds once backed off, not one every three.
    expect(server.calls.length - 1).toBeLessThan(70)
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })

  it('a code already collected answers 410, and the app says so instead of retrying', async () => {
    const first = await start()
    onWake = () => {
      if (server.calls.length === 2) server.approve('ABCD-EF01')
    }
    expect((await first.outcome).kind).toBe('paired')

    // The same pairing again (say, a copy kept from before a restart).
    const kept = {
      server: SERVER,
      pairingId: 'pairing-1',
      secret: String(server.calls[0]?.body.secret),
      code: 'ABCD-EF01',
      deadline: clock + 60_000,
      pollInterval: 3,
    }
    const callsBefore = server.calls.length
    const again = resumePairing({ client: client(), pending: kept, sleep, now })
    expect(await again.outcome).toEqual({ kind: 'gone' })
    expect(server.calls.length - callsBefore).toBe(1)
    expect(server.minted).toBe(1)
  })

  it('a wrong secret is a 404 and stops at once', async () => {
    const handle = await start()
    handle.cancel()
    await handle.outcome
    const forged = resumePairing({
      client: client(),
      pending: { server: SERVER, pairingId: 'pairing-1', secret: 'x'.repeat(43), code: 'ABCD-EF01', deadline: clock + 60_000, pollInterval: 3 },
      sleep,
      now,
    })
    expect(await forged.outcome).toEqual({ kind: 'unknown' })
  })

  it('cancel ends the wait at once and drops the kept secret', async () => {
    let release: () => void = () => {}
    const handle = await startPairing({
      client: client(),
      server: SERVER,
      deviceName: 'd',
      random: seededRandom,
      now,
      sleep: () => new Promise<void>((resolve) => (release = resolve)),
    })
    if (handle.kind !== 'started') throw new Error('not started')
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(true)
    handle.handle.cancel()
    expect(await handle.handle.outcome).toEqual({ kind: 'cancelled' })
    release()
    expect(server.calls).toHaveLength(1) // no collect after cancel
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })

  it('detach stops collecting but keeps the secret for a resume', async () => {
    let release: () => void = () => {}
    const handle = await startPairing({
      client: client(),
      server: SERVER,
      deviceName: 'd',
      random: seededRandom,
      now,
      sleep: () => new Promise<void>((resolve) => (release = resolve)),
    })
    if (handle.kind !== 'started') throw new Error('not started')
    handle.handle.detach()
    expect(await handle.handle.outcome).toEqual({ kind: 'cancelled' })
    release()
    await Promise.resolve()
    expect(server.calls).toHaveLength(1) // no collect after detach
    expect(loadPendingPairing(SERVER, now)?.pairingId).toBe('pairing-1')
  })

  it('a token that arrives after detach is kept, and the resume hands it over without collecting again', async () => {
    const gate = gateCollects()
    const started = await startPairing({ client: gate.client, server: SERVER, deviceName: 'd', random: seededRandom, now, sleep })
    if (started.kind !== 'started') throw new Error('not started')
    await gate.inFlight()
    server.approve('ABCD-EF01')
    started.handle.detach()
    gate.release() // the in-flight collect comes back 201
    expect(await started.handle.outcome).toEqual({ kind: 'cancelled' })
    expect(server.minted).toBe(1)

    const kept = loadPendingPairing(SERVER, now)
    if (kept === undefined) throw new Error('nothing kept')
    const calls = server.calls.length
    const resumed = resumePairing({ client: client(), pending: kept, sleep, now })
    expect(await resumed.outcome).toEqual({
      kind: 'paired',
      token: 'bpapp_minted_1',
      workspaceId: 'ws-1',
      permissions: ['read', 'write', 'chat'],
    })
    expect(server.calls).toHaveLength(calls) // handed over, not collected again
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })

  it('a resume waits for the detached loop, so its late token is not lost to a 410', async () => {
    const gate = gateCollects()
    const started = await startPairing({ client: gate.client, server: SERVER, deviceName: 'd', random: seededRandom, now, sleep })
    if (started.kind !== 'started') throw new Error('not started')
    await gate.inFlight()
    server.approve('ABCD-EF01')
    started.handle.detach()
    const kept = loadPendingPairing(SERVER, now)
    if (kept === undefined) throw new Error('nothing kept')
    // The new screen resumes while the old collect is still out.
    const resumed = resumePairing({ client: client(), pending: kept, sleep, now })
    gate.release()
    expect(await resumed.outcome).toMatchObject({ kind: 'paired', token: 'bpapp_minted_1' })
    expect(server.calls.filter((c) => c.path.endsWith('/collect'))).toHaveLength(1)
  })

  it('a token that arrives after a user cancel is not taken, and nothing is kept', async () => {
    const gate = gateCollects()
    const started = await startPairing({ client: gate.client, server: SERVER, deviceName: 'd', random: seededRandom, now, sleep })
    if (started.kind !== 'started') throw new Error('not started')
    await gate.inFlight()
    server.approve('ABCD-EF01')
    started.handle.cancel()
    gate.release()
    expect(await started.handle.outcome).toEqual({ kind: 'cancelled' })
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })

  it('a cancelled flow that ends late does not drop the pairing started after it', async () => {
    const first = await startPairing({ client: client(), server: SERVER, deviceName: 'd', random: seededRandom, now, sleep: () => new Promise(() => {}) })
    if (first.kind !== 'started') throw new Error('not started')
    const second = await startPairing({ client: client(), server: SERVER, deviceName: 'd', random: seededRandom, now, sleep: () => new Promise(() => {}) })
    if (second.kind !== 'started') throw new Error('not started')
    first.handle.cancel()
    await first.handle.outcome
    expect(JSON.parse(store.map.get(PENDING_PAIRING_KEY) ?? '{}').pairingId).toBe('pairing-2')
    second.handle.cancel()
    await second.handle.outcome
  })
})

describe('429 and network errors', () => {
  it('a 429 on start is a result with the Retry-After, and keeps nothing', async () => {
    server.startFaults.push({ kind: 'rate_limited', retryAfter: 60 })
    const res = await startPairing({ client: client(), server: SERVER, deviceName: 'd', random: seededRandom, sleep, now })
    expect(res).toEqual({ kind: 'rate_limited', retryAfterSeconds: 60 })
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })

  it('a 429 on collect waits the Retry-After, then carries on to the token', async () => {
    server.collectFaults.push({ kind: 'rate_limited', retryAfter: 45 })
    const handle = await start()
    onWake = () => {
      if (server.calls.length === 3) server.approve('ABCD-EF01')
    }
    expect((await handle.outcome).kind).toBe('paired')
    expect(waits.slice(0, 2)).toEqual([3000, 45_000])
    expect(progress[0]).toEqual({ kind: 'retrying', reason: 'rate_limited', waitMs: 45_000 })
  })

  it('network errors and 5xx back off 2×, 4×, … up to 30 s and recover', async () => {
    server.collectFaults.push(
      { kind: 'network' },
      { kind: 'network' },
      { kind: 'status', status: 503 },
      { kind: 'network' },
    )
    const handle = await start()
    onWake = () => {
      if (server.calls.length === 6) server.approve('ABCD-EF01')
    }
    expect((await handle.outcome).kind).toBe('paired')
    expect(waits.slice(0, 5)).toEqual([3000, 6000, 12_000, 24_000, MAX_ERROR_WAIT_MS])
    expect(progress.slice(0, 4).every((p) => p.kind === 'retrying' && p.reason === 'network')).toBe(true)
  })

  it('an unexpected 4xx stops instead of repeating itself for ten minutes', async () => {
    server.collectFaults.push({ kind: 'status', status: 400 })
    const handle = await start()
    expect(await handle.outcome).toEqual({ kind: 'failed', status: 400 })
    expect(server.calls).toHaveLength(2)
  })

  it('a network error on start throws, for the screen to offer a retry', async () => {
    server.startFaults.push({ kind: 'network' })
    await expect(
      startPairing({ client: client(), server: SERVER, deviceName: 'd', random: seededRandom, sleep, now }),
    ).rejects.toThrow('Network request failed')
  })
})

describe('the kept pairing', () => {
  it('is picked up for the same server after a restart, and only for it', async () => {
    const handle = await startPairing({ client: client(), server: SERVER, deviceName: 'd', random: seededRandom, now, sleep: () => new Promise(() => {}) })
    if (handle.kind !== 'started') throw new Error('not started')
    expect(loadPendingPairing('https://BP.example/', now)?.pairingId).toBe('pairing-1')
    expect(loadPendingPairing('https://other.example', now)).toBeUndefined()
    clock += 10 * 60 * 1000
    expect(loadPendingPairing(SERVER, now)).toBeUndefined()
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false) // a dead one is dropped
  })

  it('a corrupt kept value is dropped, never thrown', () => {
    store.map.set(PENDING_PAIRING_KEY, '{nope')
    expect(loadPendingPairing(SERVER, now)).toBeUndefined()
    expect(store.map.has(PENDING_PAIRING_KEY)).toBe(false)
  })
})

describe('the secret', () => {
  it('is 32 bytes, base64url without padding', () => {
    expect(base64Url(Uint8Array.from([0xfb, 0xff]))).toBe('-_8')
    expect(base64Url(new Uint8Array([102, 111, 111, 98, 97, 114]))).toBe('Zm9vYmFy')
    expect(newPairingSecret(seededRandom)).toMatch(/^[A-Za-z0-9_-]{43}$/)
  })

  it('refuses a missing, short or all-zero random source instead of weakening it', () => {
    expect(() => newPairingSecret(() => new Uint8Array(32))).toThrow(NoSecureRandomError)
    expect(() => newPairingSecret(() => new Uint8Array(16).fill(1))).toThrow(NoSecureRandomError)
    expect(() => newPairingSecret(() => undefined as unknown as Uint8Array)).toThrow(NoSecureRandomError)
  })
})

describe('client helpers', () => {
  it('reads Retry-After from the header, then the body, then defaults', () => {
    expect(retryAfterSeconds('12', undefined)).toBe(12)
    expect(retryAfterSeconds(null, { error: { details: { retry_after: 30 } } })).toBe(30)
    expect(retryAfterSeconds(null, {})).toBe(60)
  })

  it('measures on the server Date, caps at ten minutes and never goes negative', () => {
    const exp = isoMicro(T0 + 600_000)
    const date = (ms: number) => new Date(ms).toUTCString()
    expect(remainingMs(exp, date(T0 + 60_000))).toBe(540_000)
    expect(remainingMs(exp, date(T0 - 3_600_000))).toBe(600_000)
    expect(remainingMs(exp, date(T0 + 700_000))).toBe(0)
    expect(remainingMs('not a date', date(T0))).toBe(600_000)
  })

  it('without a usable Date header, gives the full ten minutes instead of reading the phone clock', () => {
    const exp = isoMicro(T0 + 600_000)
    expect(remainingMs(exp, null)).toBe(600_000)
    expect(remainingMs(exp, '')).toBe(600_000)
    expect(remainingMs(exp, 'yesterday')).toBe(600_000)
  })

  it('parses microsecond timestamps itself, not through the engine', () => {
    expect(parseIsoTimestamp('2026-12-11T12:10:00.123456Z')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0, 123))
    expect(parseIsoTimestamp('2026-12-11T12:10:00Z')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0))
    expect(parseIsoTimestamp('2026-12-11T12:10:00.5Z')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0, 500))
    expect(parseIsoTimestamp('2026-12-11T13:10:00.000001+01:00')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0))
    expect(parseIsoTimestamp('2026-12-11T07:40:00-04:30')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0))
    for (const bad of ['', 'nope', '2026-12-11', '2026-12-11T12:10:00', '2026-02-31T00:00:00Z', '2026-13-01T00:00:00Z']) {
      expect(parseIsoTimestamp(bad)).toBeNaN()
    }
    expect(parseHttpDate('Fri, 11 Dec 2026 12:10:00 GMT')).toBe(Date.UTC(2026, 11, 11, 12, 10, 0))
    expect(parseHttpDate(new Date(T0).toUTCString())).toBe(T0)
    expect(parseHttpDate('Fri, 11 Foo 2026 12:10:00 GMT')).toBeNaN()
  })
})
