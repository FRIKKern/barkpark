import { describe, it, expect, beforeAll, afterAll, afterEach } from 'vitest'
import { http, HttpResponse, delay } from 'msw'
import { server } from './fixtures/server'
import { TEST_BASE_URL, TEST_DATASET, resetFixtures } from './fixtures/handlers'
import { createListenHandle } from '../src/listen'
import type { BarkparkClientConfig, ListenEvent } from '../src/types'

// #27410: the server's welcome frame now carries `eventLogId`, and one
// `event: replay-finished` (no `id:` line) follows the replay. This client
// knows neither. It must keep streaming as before: the stream does not end or
// count a dropped frame, mutations still arrive, and a reconnect resumes from
// the last MUTATION id, because the new frame carries no `id:` line.

const config: BarkparkClientConfig = {
  projectUrl: TEST_BASE_URL,
  dataset: TEST_DATASET,
  apiVersion: '2026-04-17',
  token: 'test-token',
}

const enc = new TextEncoder()

const WELCOME =
  'id: 5\nevent: welcome\ndata: {"type":"welcome","eventLogId":"0b5c1a52-5a43-4f52-9a43-6c1f0f3f2e11"}\n\n'

const REPLAY_FINISHED =
  'event: replay-finished\ndata: {"type":"replay-finished","lastEventId":9}\n\n'

function mutation(id: number): string {
  return `id: ${id}\nevent: mutation\ndata: ${JSON.stringify({
    eventId: id,
    mutation: 'update',
    type: 'post',
    documentId: `p${id}`,
    previousRev: null,
  })}\n\n`
}

beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))
afterEach(() => {
  server.resetHandlers()
  resetFixtures()
})
afterAll(() => server.close())

describe('listen: a client that does not know eventLogId or replay-finished', () => {
  it('keeps streaming, and resumes from the last mutation id', async () => {
    const seenHeaders: Array<string | null> = []
    const dropped: string[] = []
    let call = 0

    server.use(
      http.get(`${TEST_BASE_URL}/v1/data/listen/:dataset`, ({ request }) => {
        seenHeaders.push(request.headers.get('last-event-id'))
        call++
        const frames = call === 1 ? [WELCOME, mutation(6), REPLAY_FINISHED] : [mutation(10)]
        const stream = new ReadableStream<Uint8Array>({
          async start(controller) {
            for (const f of frames) controller.enqueue(enc.encode(f))
            await delay(5)
            controller.close()
          },
        })
        return new HttpResponse(stream, {
          status: 200,
          headers: { 'content-type': 'text/event-stream' },
        })
      }),
    )

    const events: ListenEvent[] = []
    const handle = createListenHandle(config, 'post', undefined, {
      reconnectBaseMs: 10,
      onDroppedFrame: (raw) => dropped.push(raw),
    })
    for await (const evt of handle) {
      events.push(evt)
      if (events.length >= 4) break
    }

    // Today's rule for an unknown event name: it surfaces as a `welcome`.
    expect(events.map((e) => [e.type, e.eventId, e.documentId])).toEqual([
      ['welcome', '5', undefined],
      ['mutation', '6', 'p6'],
      ['welcome', '', undefined],
      ['mutation', '10', 'p10'],
    ])
    expect(dropped).toEqual([])
    expect(seenHeaders).toEqual([null, '6'])
  })
})
