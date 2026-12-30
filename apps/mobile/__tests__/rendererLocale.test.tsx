// The PortableDoc renderer's own words follow the workspace language
// (task-5ba3360aecba7a99). The mobile renderer printed a hard-coded Norwegian
// «Kilde» under every data-viz figure, so an English workspace read
// "Kilde: …". It now says Source/Sources in English and Kilde/Kilder in
// nb-NO, as the Elixir and @barkpark/react renderers do (#22689).
import type { ReactNode } from 'react'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'

import { resetWorkspaceLocaleCache, useWorkspaceLocale } from '../src/api/workspace'
import { renderBlockNative, type BlockCtx } from '../src/papers/portabledoc/blocks'
import { chromeWord } from '../src/papers/portabledoc/chrome'
import { light } from '../src/ui/theme'

jest.mock('react-native-webview', () => ({ WebView: () => null }))

// Mount the block and read every string its Text hosts paint.
function text(node: ReactNode): string {
  let tree: ReactTestRenderer | undefined
  act(() => {
    tree = create(<>{node}</>)
  })
  const out = strings(tree!.toJSON()).join('')
  act(() => tree!.unmount())
  return out
}

// Every text leaf of the rendered host tree, in order.
function strings(node: unknown): string[] {
  if (typeof node === 'string') return [node]
  if (Array.isArray(node)) return node.flatMap(strings)
  if (node && typeof node === 'object' && 'children' in node)
    return strings((node as { children: unknown }).children)
  return []
}

const oneSource = { type: 'stat', value: '42', label: 'answers', source: 'commit:591fdcd53' }
const twoSources = {
  type: 'stats',
  items: [
    { value: '7', label: 'seven', source: 'commit:aaa1111' },
    { value: '9', label: 'nine', source: 'commit:bbb2222' },
  ],
}

function render(block: unknown, locale?: string): string {
  const ctx: BlockCtx = { theme: light, ...(locale !== undefined && { locale }) }
  return text(renderBlockNative(block, ctx, 0))
}

describe('the data-viz source stamp follows the workspace language', () => {
  test('English: Source / Sources', () => {
    expect(render(oneSource, 'en')).toContain('Source: ')
    expect(render(twoSources, 'en')).toContain('Sources: ')
    expect(render(oneSource, 'en')).not.toContain('Kilde')
  })

  test('no locale is English (the default)', () => {
    expect(render(oneSource)).toContain('Source: ')
    expect(render(twoSources)).toContain('Sources: ')
  })

  test('nb-NO: Kilde / Kilder', () => {
    expect(render(oneSource, 'nb-NO')).toContain('Kilde: ')
    expect(render(twoSources, 'nb-NO')).toContain('Kilder: ')
    expect(render(oneSource, 'nb-NO')).not.toContain('Source')
  })

  test('an unknown locale and an unknown word fall back to English', () => {
    expect(chromeWord('xx-XX', 'Source')).toBe('Source')
    expect(chromeWord('nb-NO', 'Not a chrome word')).toBe('Not a chrome word')
  })
})

// The hook keeps one read per connection for the app run. A failed first read
// (offline, a server blip) must not pin English until the app restarts.
describe('useWorkspaceLocale', () => {
  type Client = Parameters<typeof useWorkspaceLocale>[0]
  const nb = { ok: true, status: 200, json: async () => ({ locale: 'nb-NO' }) }
  let seen = ''

  function Probe({ client, connection = 'conn' }: { client: Client; connection?: string }) {
    seen = useWorkspaceLocale(client, connection)
    return null
  }

  // Mount, let the read settle, unmount; the locale the hook last showed.
  async function mount(client: Client): Promise<string> {
    let tree: ReactTestRenderer | undefined
    await act(async () => {
      tree = create(<Probe client={client} />)
    })
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0))
    })
    const shown = seen
    await act(async () => tree!.unmount())
    return shown
  }

  beforeEach(() => {
    resetWorkspaceLocaleCache()
    seen = ''
  })

  const client = (impl: () => Promise<unknown>) =>
    ({ fetchRaw: jest.fn(impl) }) as unknown as Client

  // Start in Norwegian so an unresolved read cannot pass on the initial 'en'.
  async function switchTo(client: Client): Promise<string> {
    const initial = { fetchRaw: jest.fn().mockResolvedValue(nb) } as unknown as Client
    let tree!: ReactTestRenderer
    await act(async () => {
      tree = create(<Probe client={initial} connection="initial" />)
    })
    try {
      expect(seen).toBe('nb-NO')
      await act(async () => {
        tree.update(<Probe client={client} />)
      })
      return seen
    } finally {
      await act(async () => tree.unmount())
    }
  }

  test('reads the locale the server reports', async () => {
    const c = client(async () => ({ ok: true, json: async () => ({ locale: 'nb-NO' }) }))
    await expect(mount(c)).resolves.toBe('nb-NO')
    expect(c.fetchRaw).toHaveBeenCalledWith('/v1/workspace/locale')
  })

  test('a 404 (unscoped connection) is English', async () => {
    const c = client(async () => ({ ok: false, status: 404, json: async () => ({}) }))
    await expect(switchTo(c)).resolves.toBe('en')
    expect(c.fetchRaw).toHaveBeenCalledWith('/v1/workspace/locale')
  })

  test('offline is English', async () => {
    const c = client(async () => {
      throw new Error('network down')
    })
    await expect(switchTo(c)).resolves.toBe('en')
    expect(c.fetchRaw).toHaveBeenCalledWith('/v1/workspace/locale')
  })

  test('a first read that throws is read again on the next mount', async () => {
    const fetchRaw = jest
      .fn()
      .mockRejectedValueOnce(new Error('network down'))
      .mockResolvedValue(nb)
    const client = { fetchRaw } as unknown as Client
    expect(await mount(client)).toBe('en')
    expect(await mount(client)).toBe('nb-NO')
    expect(fetchRaw).toHaveBeenCalledTimes(2)
  })

  test('a 5xx first read is read again on the next mount', async () => {
    const fetchRaw = jest
      .fn()
      .mockResolvedValueOnce({ ok: false, status: 503, json: async () => ({}) })
      .mockResolvedValue(nb)
    const client = { fetchRaw } as unknown as Client
    expect(await mount(client)).toBe('en')
    expect(await mount(client)).toBe('nb-NO')
  })

  test.each([
    { name: 'a missing locale', body: {} },
    { name: 'an empty locale', body: { locale: '' } },
    { name: 'a whitespace-only locale', body: { locale: '   ' } },
    { name: 'a non-string locale', body: { locale: 123 } },
    { name: 'a null body', body: null },
    { name: 'an undefined body', body: undefined },
  ])('a 200 with $name is read again on the next mount', async ({ body }) => {
    const fetchRaw = jest
      .fn()
      .mockResolvedValueOnce({ ok: true, status: 200, json: async () => body })
      .mockResolvedValue(nb)
    const client = { fetchRaw } as unknown as Client
    expect(await mount(client)).toBe('en')
    expect(fetchRaw).toHaveBeenCalledTimes(1)
    expect(await mount(client)).toBe('nb-NO')
    expect(fetchRaw).toHaveBeenCalledTimes(2)
  })

  test('a successful read is fetched once for two mounts', async () => {
    const fetchRaw = jest.fn().mockResolvedValue(nb)
    const client = { fetchRaw } as unknown as Client
    expect(await mount(client)).toBe('nb-NO')
    expect(await mount(client)).toBe('nb-NO')
    expect(fetchRaw).toHaveBeenCalledTimes(1)
  })

  test('two concurrent mounts share a pending locale read', async () => {
    const fetchRaw = jest.fn().mockResolvedValue(nb)
    const client = { fetchRaw } as unknown as Client
    let tree: ReactTestRenderer | undefined
    await act(async () => {
      tree = create(
        <>
          <Probe client={client} />
          <Probe client={client} />
        </>,
      )
    })
    expect(seen).toBe('nb-NO')
    expect(fetchRaw).toHaveBeenCalledTimes(1)
    await act(async () => tree!.unmount())
  })

  test('a 404 (unscoped connection) stays English without a second read', async () => {
    const fetchRaw = jest.fn().mockResolvedValue({ ok: false, status: 404, json: async () => ({}) })
    const client = { fetchRaw } as unknown as Client
    expect(await mount(client)).toBe('en')
    expect(await mount(client)).toBe('en')
    expect(fetchRaw).toHaveBeenCalledTimes(1)
  })
})
