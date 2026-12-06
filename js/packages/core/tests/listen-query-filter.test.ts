// client.listen() speaks the listen stream's two richer narrowing forms
// (docs/api-v1.md §7): `filter[f]=v1,v2` (any of) through `op: 'in'`, and a GROQ
// `?query=` with `$name=<JSON>` params and `includeResult=false`, whose frames
// carry Sanity's `transition`. Each test pins the URL the server receives.
import { describe, it, expect, beforeAll, afterAll, afterEach } from 'vitest'
import { http, HttpResponse, delay } from 'msw'
import { server } from './fixtures/server'
import { TEST_BASE_URL, TEST_DATASET, TEST_API_VERSION, resetFixtures } from './fixtures/handlers'
import { createClient } from '../src/client'
import { BarkparkValidationError } from '../src/errors'
import type { BarkparkClientConfig, ListenEvent, ListenFilter } from '../src/types'
import type { ListenOptions } from '../src/listen'

const config: BarkparkClientConfig = {
  projectUrl: TEST_BASE_URL,
  dataset: TEST_DATASET,
  apiVersion: TEST_API_VERSION,
  token: 'test-token',
}

beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))
afterEach(() => {
  server.resetHandlers()
  resetFixtures()
})
afterAll(() => server.close())

// Serve a welcome frame, then `frames` as mutation frames, then hold the stream
// open so the iterator never reaches the reconnect path. Returns the URL seen.
function serve(frames: Array<Record<string, unknown>> = []): { url: () => URL } {
  let seen: URL | undefined
  server.use(
    http.get(`${TEST_BASE_URL}/v1/data/listen/:dataset`, ({ request }) => {
      seen = new URL(request.url)
      const stream = new ReadableStream<Uint8Array>({
        async start(controller) {
          const enc = new TextEncoder()
          controller.enqueue(enc.encode(`event: welcome\ndata: {"type":"welcome"}\n\n`))
          for (const f of frames) {
            controller.enqueue(
              enc.encode(`id: ${f.eventId}\nevent: mutation\ndata: ${JSON.stringify(f)}\n\n`),
            )
          }
          await delay(5_000)
          controller.close()
        },
      })
      return new HttpResponse(stream, {
        status: 200,
        headers: { 'content-type': 'text/event-stream' },
      })
    }),
  )
  return {
    url: () => {
      if (!seen) throw new Error('no listen request was made')
      return seen
    },
  }
}

async function take(
  filter: ListenFilter | undefined,
  opts: ListenOptions,
  n: number,
): Promise<ListenEvent[]> {
  const handle = createClient(config).listen('post', filter, { maxReconnects: 0, ...opts })
  const events: ListenEvent[] = []
  try {
    for await (const ev of handle) {
      events.push(ev)
      if (events.length >= n) break
    }
  } finally {
    handle.unsubscribe()
  }
  return events
}

describe("listen filter op 'in'", () => {
  it('sends filter[status]=a,b, the comma-joined any-of the server reads', async () => {
    const s = serve()
    await take([{ field: 'status', op: 'in', value: ['a', 'b'] }], {}, 1)
    expect(s.url().searchParams.get('filter[status]')).toBe('a,b')
  })

  it('sits beside an eq filter, each on its own field', async () => {
    const s = serve()
    await take(
      [
        { field: 'status', op: 'in', value: ['draft', 'review'] },
        { field: 'lang', op: 'eq', value: 'nb' },
      ],
      {},
      1,
    )
    expect(s.url().searchParams.get('filter[status]')).toBe('draft,review')
    expect(s.url().searchParams.get('filter[lang]')).toBe('nb')
  })

  it('refuses a listed value holding a comma, which the server would split in two', () => {
    const c = createClient(config)
    expect(() => c.listen('post', [{ field: 'title', op: 'in', value: ['a,b', 'c'] }])).toThrow(
      BarkparkValidationError,
    )
  })

  it('refuses an empty list and a value that is not a list', () => {
    const c = createClient(config)
    expect(() => c.listen('post', [{ field: 'status', op: 'in', value: [] }])).toThrow(
      BarkparkValidationError,
    )
    const scalar = [{ field: 'status', op: 'in', value: 'a' }] as unknown as ListenFilter
    expect(() => c.listen('post', scalar)).toThrow(BarkparkValidationError)
  })

  it('still throws on every op other than eq and in', () => {
    const c = createClient(config)
    for (const op of ['neq', 'nin', 'gt', 'contains']) {
      const filter = [{ field: 'status', op, value: 'a' }] as unknown as ListenFilter
      expect(() => c.listen('post', filter)).toThrow(BarkparkValidationError)
      expect(() => c.listen('post', filter)).toThrow(`'${op}'`)
    }
  })
})

describe('listen query option', () => {
  it('sends query and each param as $name=<JSON>', async () => {
    const s = serve()
    await take(
      undefined,
      {
        query: '*[_type == "post" && status in $states && rank > $min]',
        params: { states: ['a', 'b'], min: 3 },
      },
      1,
    )
    const q = s.url().searchParams
    expect(q.get('query')).toBe('*[_type == "post" && status in $states && rank > $min]')
    expect(q.get('$states')).toBe('["a","b"]')
    expect(q.get('$min')).toBe('3')
    expect(q.has('includeResult')).toBe(false)
  })

  it('sends includeResult=false only when asked', async () => {
    const s = serve()
    await take(undefined, { query: '*[_type == "post"]', includeResult: false }, 1)
    expect(s.url().searchParams.get('includeResult')).toBe('false')
  })

  it('sends no query and no params when no query is given', async () => {
    const s = serve()
    await take(undefined, { params: { min: 3 } }, 1)
    expect(s.url().searchParams.has('query')).toBe(false)
    expect(s.url().searchParams.has('$min')).toBe(false)
  })

  it('yields events carrying transition appear, update and disappear', async () => {
    const frame = (eventId: number, transition: string) => ({
      eventId,
      mutation: 'update',
      type: 'post',
      documentId: `p${eventId}`,
      rev: 'a'.repeat(32),
      previousRev: 'b'.repeat(32),
      transition,
    })
    serve([frame(1, 'appear'), frame(2, 'update'), frame(3, 'disappear'), frame(4, 'sideways')])
    const events = await take(undefined, { query: '*[_type == "post"]' }, 5)
    const mutations = events.filter((e) => e.type === 'mutation')
    expect(mutations.map((e) => e.transition)).toEqual([
      'appear',
      'update',
      'disappear',
      undefined, // an unknown transition is not passed on as one
    ])
  })
})
