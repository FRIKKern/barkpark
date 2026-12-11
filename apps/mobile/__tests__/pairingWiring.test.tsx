// Pairing through the REAL App shell: the "Pair this phone" line, the
// ConnectScreen paste fallback's "Pair with a code" link, the real PairScreen
// and the real appConfig persistence, against the mocked instance
// (support/fakePairingServer.ts) on jest's fake timers. The flow's own sleep
// is the real setTimeout, so these probes also pin the screen's wiring of it.
//
// What each probe would catch if the wiring broke:
//   • token stored in the blob, or not stored at all → "lands in the
//     SecretStore" reds (the blob must hold no bpapp_ token)
//   • Cancel that leaves the loop running → "cancel" reds on the collect count
//   • the 410 / 429 endings rendered as a spinner → their copy probes red
import { act, create, type ReactTestInstance, type ReactTestRenderer } from 'react-test-renderer'

import App from '../App'
import { createCloudClient, type CloudBarkpark } from '../src/cloud/api'
import { createPairingClient } from '../src/api/pairing'
import { CacheStore, setCacheForTesting, type SqlDriver } from '../src/state/cache'
import { loadConfig, saveConfig } from '../src/state/appConfig'
import { getStorage, setStorageForTesting } from '../src/state/storage'
import { setSecretStoreForTesting, type SecretStore } from '../src/state/secrets'
import { PENDING_PAIRING_KEY } from '../src/pairing/pairingFlow'
import { PAIR_INSTRUCTION } from '../src/screens/PairScreen'
import { FakePairingServer } from './support/fakePairingServer'

jest.mock('../src/api/instance', () => ({
  ...jest.requireActual('../src/api/instance'),
  fetchPrimeBrief: jest.fn(() => Promise.resolve({ inProgress: [], ready: [], counts: {}, help: [] })),
}))
jest.mock('../src/api/chat', () => ({
  ...jest.requireActual('../src/api/chat'),
  fetchChatRollup: jest.fn(() => Promise.resolve({ counts: { blocked: 0 }, state: 'idle' })),
  listChatSessions: jest.fn(() => Promise.resolve([])),
  streamFleetEvents: jest.fn(() => new Promise(() => {})),
}))
jest.mock('../src/cloud/api', () => ({
  ...jest.requireActual('../src/cloud/api'),
  createCloudClient: jest.fn(),
}))
// The instance's pairing routes: the real client over the fake server's fetch.
jest.mock('../src/api/pairing', () => {
  const actual = jest.requireActual('../src/api/pairing')
  return { ...actual, createPairingClient: jest.fn() }
})
// A deterministic CSPRNG stand-in (the real one is native).
jest.mock('expo-crypto', () => ({
  getRandomBytes: (n: number) => Uint8Array.from({ length: n }, (_, i) => (i * 29 + 7) % 256),
}))
jest.mock('react-native-webview', () => ({ WebView: () => null }))
jest.mock('expo-haptics', () => ({
  impactAsync: jest.fn(() => Promise.resolve()),
  notificationAsync: jest.fn(() => Promise.resolve()),
  selectionAsync: jest.fn(() => Promise.resolve()),
  ImpactFeedbackStyle: { Light: 'light', Medium: 'medium', Heavy: 'heavy' },
  NotificationFeedbackType: { Success: 'success', Warning: 'warning', Error: 'error' },
}))

const mockCloudClient = createCloudClient as jest.Mock
const mockPairingClient = createPairingClient as jest.Mock
const realPairingClient = jest.requireActual('../src/api/pairing').createPairingClient as typeof createPairingClient

const A = 'https://a.example'
const CLOUD = 'https://api.barkpark.cloud'

class DurableStore implements SecretStore {
  readonly durable = true
  readonly map = new Map<string, string>()
  get(key: string) {
    return this.map.get(key)
  }
  set(key: string, value: string) {
    this.map.set(key, value)
  }
  delete(key: string) {
    this.map.delete(key)
  }
}

let server: FakePairingServer
let secrets: DurableStore

function freshCache(): void {
  // eslint-disable-next-line @typescript-eslint/no-require-imports
  const { DatabaseSync } = require('node:sqlite') as {
    DatabaseSync: new (path: string) => { exec(sql: string): void; prepare(sql: string): { run(...p: unknown[]): unknown; get(...p: unknown[]): unknown } }
  }
  const db = new DatabaseSync(':memory:')
  let clock = 1_000_000
  const driver: SqlDriver = {
    exec: (sql) => db.exec(sql),
    run: (sql, ...params) => {
      db.prepare(sql).run(...params)
    },
    first: (sql, ...params) => (db.prepare(sql).get(...params) as Record<string, unknown> | undefined) ?? undefined,
  }
  setCacheForTesting(new CacheStore(driver, () => ++clock))
}

function cloudFleet(list: CloudBarkpark[]): void {
  mockCloudClient.mockReturnValue({
    deviceStart: jest.fn(),
    devicePoll: jest.fn(),
    listAllBarkparks: jest.fn(() => Promise.resolve(list)),
    getCredentialsForTeam: jest.fn(() => Promise.resolve({ adminToken: '', url: '', host: '' })),
    mintAppToken: jest.fn(() => Promise.resolve({ kind: 'unsupported' })),
  })
}

/** Connected through Cloud: the token the Cloud path gave, not a paired one. */
function seedConnected(): void {
  saveConfig({
    cloudUrl: CLOUD,
    cloudToken: 'cloud-tok',
    cloudTeam: 'team-1',
    server: A,
    token: 'cloud-minted-tok',
    dataset: 'production',
    knownServers: [{ server: A, name: 'Alpha', instanceId: 'inst-a', team: 'Team', dataset: 'production' }],
  })
}

function textOf(tree: ReactTestRenderer): string {
  const out: string[] = []
  const walk = (node: unknown): void => {
    if (node === null || node === undefined || typeof node === 'boolean') return
    if (typeof node === 'string' || typeof node === 'number') {
      out.push(String(node))
      return
    }
    if (Array.isArray(node)) {
      for (const child of node) walk(child)
      return
    }
    walk((node as { children?: unknown }).children ?? null)
  }
  walk(tree.toJSON())
  return out.join(' ')
}

function textOfInstance(inst: ReactTestInstance): string {
  const out: string[] = []
  const walk = (n: ReactTestInstance | string): void => {
    if (typeof n === 'string') {
      out.push(n)
      return
    }
    for (const child of n.children) walk(child)
  }
  walk(inst)
  return out.join(' ')
}

function pressableWithText(tree: ReactTestRenderer, label: string): ReactTestInstance {
  const hits = tree.root.findAll(
    (n: ReactTestInstance) => n.props.accessibilityRole === 'button' && textOfInstance(n).includes(label),
    { deep: false },
  )
  if (hits[0] === undefined) throw new Error(`no "${label}" button in the mounted tree`)
  return hits[0]
}

async function mountApp(): Promise<ReactTestRenderer> {
  let tree: ReactTestRenderer
  await act(async () => {
    tree = create(<App />)
  })
  return tree!
}

async function press(tree: ReactTestRenderer, label: string): Promise<void> {
  await act(async () => {
    pressableWithText(tree, label).props.onPress()
  })
}

async function advance(ms: number): Promise<void> {
  await act(async () => {
    await jest.advanceTimersByTimeAsync(ms)
  })
}

const collects = () => server.calls.filter((c) => c.path.endsWith('/collect')).length

beforeEach(() => {
  jest.useFakeTimers({ now: Date.UTC(2026, 11, 11, 12, 0, 0) })
  setStorageForTesting(undefined)
  secrets = new DurableStore()
  setSecretStoreForTesting(secrets)
  freshCache()
  cloudFleet([])
  server = new FakePairingServer(A, () => Date.now())
  mockPairingClient.mockImplementation((config: { server: string; now?: () => number }) =>
    realPairingClient({ ...config, fetch: server.fetch }),
  )
})

afterEach(() => {
  setCacheForTesting(undefined)
  setStorageForTesting(undefined)
  jest.clearAllTimers()
  jest.useRealTimers()
})

describe('pairing from the connected shell', () => {
  it('shows the code, its expiry and the instruction, then stores the token in the SecretStore', async () => {
    seedConnected()
    const app = await mountApp()
    try {
      await press(app, 'Pair this phone with a code from Studio')
      const shown = textOf(app)
      expect(shown).toContain('ABCD-EF01')
      expect(shown).toContain(PAIR_INSTRUCTION)
      expect(shown).toContain('Expires in 10:00')
      expect(shown).toContain('The code works once.')
      expect(shown).toContain('Waiting for approval')
      expect(shown).toContain('Cancel')
      expect(mockPairingClient).toHaveBeenCalledWith(expect.objectContaining({ server: A }))
      expect(server.calls[0]?.body.device_name).toMatch(/^Barkpark app \(/)
      expect(secrets.map.has(PENDING_PAIRING_KEY)).toBe(true)

      // The countdown moves.
      await advance(3000)
      expect(textOf(app)).toContain('Expires in 9:57')
      expect(collects()).toBe(1)

      server.approve('ABCD-EF01')
      await advance(3750)
      expect(collects()).toBe(2)

      // Back in the shell, on the paired token, and the line is gone.
      expect(textOf(app)).not.toContain(PAIR_INSTRUCTION)
      expect(textOf(app)).not.toContain('Pair this phone')
      const config = loadConfig()
      expect(config.token).toBe('bpapp_minted_1')
      expect(config.paired).toBe(true)
      expect(config.server).toBe(A)
      expect(config.knownServers?.[0]).toMatchObject({ server: A, name: 'Alpha', instanceId: 'inst-a', team: 'Team' })

      // Keychain / Keystore holds it; the plain blob does not; the secret is gone.
      expect(secrets.map.get('barkpark.instanceToken')).toBe('bpapp_minted_1')
      expect(getStorage().getString('barkpark.config.v1')).not.toContain('bpapp_')
      expect(secrets.map.has(PENDING_PAIRING_KEY)).toBe(false)
    } finally {
      await act(async () => app.unmount())
    }
  })

  it('cancel goes back, keeps the old token and stops collecting', async () => {
    seedConnected()
    const app = await mountApp()
    try {
      await press(app, 'Pair this phone with a code from Studio')
      await advance(3000)
      expect(collects()).toBe(1)
      await press(app, 'Cancel')
      expect(textOf(app)).toContain('Pair this phone with a code from Studio')
      await advance(60_000)
      expect(collects()).toBe(1)
      expect(loadConfig().token).toBe('cloud-minted-tok')
      expect(loadConfig().paired).toBeUndefined()
      expect(secrets.map.has(PENDING_PAIRING_KEY)).toBe(false)
    } finally {
      await act(async () => app.unmount())
    }
  })

  it('a code that was already used says so and offers a new one', async () => {
    seedConnected()
    const app = await mountApp()
    try {
      await press(app, 'Pair this phone with a code from Studio')
      // Approved and collected by someone else first: the app's collect gets 410.
      server.approve('ABCD-EF01')
      const row = server.rows.get('pairing-1')
      if (row) row.status = 'collected'
      await advance(3000)
      expect(textOf(app)).toContain('This code has already been used, or it was locked.')
      expect(loadConfig().token).toBe('cloud-minted-tok')

      await press(app, 'Start again')
      expect(textOf(app)).toContain('ABCD-EF02')
    } finally {
      await act(async () => app.unmount())
    }
  })

  it('a 429 on start names the wait instead of spinning', async () => {
    seedConnected()
    server.startFaults.push({ kind: 'rate_limited', retryAfter: 60 })
    const app = await mountApp()
    try {
      await press(app, 'Pair this phone with a code from Studio')
      expect(textOf(app)).toContain('Too many pairing attempts from this network. Try again in 1 minute.')
      expect(collects()).toBe(0)
    } finally {
      await act(async () => app.unmount())
    }
  })

  it('expiry ends the wait after ten minutes', async () => {
    seedConnected()
    const app = await mountApp()
    try {
      await press(app, 'Pair this phone with a code from Studio')
      await advance(10 * 60 * 1000)
      expect(textOf(app)).toContain('The code expired before it was approved.')
      expect(loadConfig().token).toBe('cloud-minted-tok')
    } finally {
      await act(async () => app.unmount())
    }
  })

  it('a pairing kept across a restart is picked up, not started again', async () => {
    seedConnected()
    const first = await mountApp()
    await press(first, 'Pair this phone with a code from Studio')
    await act(async () => first.unmount()) // the app is killed mid-pairing
    expect(secrets.map.has(PENDING_PAIRING_KEY)).toBe(true)

    const second = await mountApp()
    try {
      await press(second, 'Pair this phone with a code from Studio')
      expect(textOf(second)).toContain('ABCD-EF01')
      expect(server.calls.filter((c) => !c.path.endsWith('/collect'))).toHaveLength(1)

      // Only the resumed loop polls: the first mount's loop stopped with it,
      // so it cannot collect the token for a screen that is gone.
      await advance(3000)
      expect(collects()).toBe(1)
      server.approve('ABCD-EF01')
      await advance(3750)
      expect(collects()).toBe(2)
      expect(loadConfig().token).toBe('bpapp_minted_1')
      expect(loadConfig().paired).toBe(true)
    } finally {
      await act(async () => second.unmount())
    }
  })
})

describe('pairing from the connect screen', () => {
  it('a Barkpark that needs a token offers pairing, and pairing connects it', async () => {
    saveConfig({ cloudUrl: CLOUD, cloudToken: 'cloud-tok', cloudTeam: 'team-1' })
    cloudFleet([{ id: 'a', name: 'Alpha', url: A, host: '', team: { id: 'team-1', name: 'Team', role: 'member' } }])
    const app = await mountApp()
    try {
      expect(textOf(app)).toContain('needs a token to connect')
      await press(app, 'Pair with a code from Studio instead')
      expect(textOf(app)).toContain('ABCD-EF01')
      server.approve('ABCD-EF01')
      await advance(3000)
      const config = loadConfig()
      expect(config.server).toBe(A)
      expect(config.token).toBe('bpapp_minted_1')
      expect(config.paired).toBe(true)
      expect(textOf(app)).not.toContain('Pair this phone')
    } finally {
      await act(async () => app.unmount())
    }
  })
})
