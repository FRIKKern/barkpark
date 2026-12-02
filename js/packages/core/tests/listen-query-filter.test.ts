import { describe, it, expect, beforeAll, afterAll, afterEach } from 'vitest'
import { http } from 'msw'
import { server } from './fixtures/server'
import { TEST_BASE_URL, TEST_DATASET, resetFixtures } from './fixtures/handlers'
import { createClient } from '../src/client'
import { BarkparkValidationError } from '../src/errors'
import type { BarkparkClient, BarkparkClientConfig, ListenEvent, ListenFilter } from '../src/types'
import type { ListenOptions } from '../src/index'

// The listen route reads `filter[f]=a,b` as any-of and `?query=*[…]` with
// `$name=<JSON>` params, `includeResult=false`, and a `transition` on each
// mutation (docs/api-v1.md §7). These pin what the SDK sends and yields.

const config: BarkparkClientConfig = {
  projectUrl: TEST_BASE_URL,
  dataset: TEST_DATASET,
  apiVersion: '2026-04-17',
  token: 'test-token',
}

// Type-level guards (declared, never executed): `in` takes a list, not one value.
function _inTakesAList(bp: BarkparkClient): void {
  bp.listen('post', [{ field: 'status', op: 'in', value: ['a', 'b'] }])
  // @ts-expect-error — `in` with a single value is a compile error
  bp.listen('post', [{ field: 'status', op: 'in', value: 'a' }])
}
void _inTakesAList

const enc = new TextEncoder()

function serveFrames(frames: string[]): { urls: URL[] } {
  const seen = { urls: [] as URL[] }
  server.use(
    http.get(`${TEST_BASE_URL}/v1/data/listen/:dataset`, ({ request }) => {
      seen.urls.push(new URL(request.url))
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          for (const f of frames) controller.enqueue(enc.encode(f))
          // never close — the test decides when to stop
        },
      })
      return new Response(stream, {
        headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' },
      })
    }),
  )
  return seen
}

const WELCOME = 'event: welcome\ndata: {"type":"welcome"}\n\n'

function mutation(id: number, transition: string): string {
  return `id: ${id}\nevent: mutation\ndata: ${JSON.stringify({
    eventId: id,
    type: 'post',
    mutation: 'update',
    documentId: `p${id}`,
    previousRev: null,
    transition,
  })}\n\n`
}

async function take(
  filter: ListenFilter | undefined,
  opts: ListenOptions | undefined,
  n: number,
): Promise<ListenEvent[]> {
  const handle = createClient(config).listen('post', filter, opts)
  const events: ListenEvent[] = []
  try {
    for await (const evt of handle) {
      events.push(evt)
      if (events.length >= n) break
    }
  } finally {
    handle.unsubscribe()
  }
  return events
}

beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))
afterEach(() => {
  server.resetHandlers()
  resetFixtures()
})
afterAll(() => server.close())

describe('listen filter: eq and in', () => {
  it("op 'in' sends filter[status]=a,b", async () => {
    const seen = serveFrames([WELCOME])
    await take([{ field: 'status', op: 'in', value: ['a', 'b'] }], undefined, 1)
    expect(seen.urls[0]?.searchParams.get('filter[status]')).toBe('a,b')
  })

  it("op 'eq' still sends one value", async () => {
    const seen = serveFrames([WELCOME])
    await take([{ field: 'status', op: 'eq', value: 'published' }], undefined, 1)
    expect(seen.urls[0]?.searchParams.get('filter[status]')).toBe('published')
  })

  it("op 'in' with a value holding a comma is refused before any request", () => {
    const seen = serveFrames([WELCOME])
    expect(() =>
      createClient(config).listen('post', [{ field: 'title', op: 'in', value: ['a,b', 'c'] }]),
    ).toThrow(BarkparkValidationError)
    expect(seen.urls).toHaveLength(0)
  })

  it("op 'in' with an empty list is refused", () => {
    expect(() =>
      createClient(config).listen('post', [{ field: 'status', op: 'in', value: [] }]),
    ).toThrow(BarkparkValidationError)
  })

  it.each(['gt', 'neq', 'match'])("op '%s' still throws", (op) => {
    const filter = [{ field: 'rank', op, value: 5 }] as unknown as ListenFilter
    expect(() => createClient(config).listen('post', filter)).toThrow(BarkparkValidationError)
  })
})

describe('listen query: query, params, includeResult, transition', () => {
  it('sends query and each param as $name=<JSON>', async () => {
    const seen = serveFrames([WELCOME])
    await take(
      undefined,
      { query: '*[_type == "post" && status == $s && rank > $r]', params: { s: 'live', r: 3 } },
      1,
    )
    const q = seen.urls[0]!.searchParams
    expect(q.get('query')).toBe('*[_type == "post" && status == $s && rank > $r]')
    expect(q.get('$s')).toBe('"live"')
    expect(q.get('$r')).toBe('3')
    expect(q.has('includeResult')).toBe(false)
  })

  it('includeResult: false sends includeResult=false', async () => {
    const seen = serveFrames([WELCOME])
    await take(undefined, { query: '*[_type == "post"]', includeResult: false }, 1)
    expect(seen.urls[0]?.searchParams.get('includeResult')).toBe('false')
  })

  it('without a query, params are not sent', async () => {
    const seen = serveFrames([WELCOME])
    await take(undefined, { params: { s: 'live' } }, 1)
    expect(seen.urls[0]?.searchParams.has('$s')).toBe(false)
    expect(seen.urls[0]?.searchParams.has('query')).toBe(false)
  })

  it('yields each mutation with its transition', async () => {
    serveFrames([
      WELCOME,
      mutation(1, 'appear'),
      mutation(2, 'update'),
      mutation(3, 'disappear'),
      mutation(4, 'sideways'),
    ])
    const events = await take(undefined, { query: '*[_type == "post"]' }, 5)
    expect(events.map((e) => e.transition)).toEqual([
      undefined,
      'appear',
      'update',
      'disappear',
      undefined,
    ])
  })
})
