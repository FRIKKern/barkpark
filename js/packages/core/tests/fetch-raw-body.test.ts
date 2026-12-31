// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { Readable } from 'node:stream'
import { expect, it, vi } from 'vitest'
import { createClient } from '../src/client'
import { BarkparkNetworkError } from '../src/errors'
import { request } from '../src/transport'

const config = {
  projectUrl: 'https://example.invalid',
  dataset: 'demo',
  apiVersion: '2026-01-01',
} as const

async function send(body: BodyInit, headers: HeadersInit = {}) {
  let sent!: RequestInit
  const client = createClient({
    ...config,
    fetch: async (_, init) => {
      sent = init!
      return new Response('ok')
    },
  })
  await client.fetchRaw('/upload', { method: 'POST', body, headers })
  return sent
}

const bytes = new Uint8Array([0, 65, 66, 255])
const form = new FormData()
form.append('name', 'sample')

it.each([
  ['FormData', form],
  ['Blob', new Blob([bytes], { type: 'image/png' })],
  ['ArrayBuffer', bytes.buffer],
  ['typed array', bytes.subarray(1, 3)],
  ['DataView', new DataView(bytes.buffer, 1, 2)],
  ['URLSearchParams', new URLSearchParams({ q: 'a b' })],
  ['ReadableStream', new Blob([bytes]).stream()],
] as const)('forwards %s unchanged and lets fetch choose the content type', async (_, body) => {
  const sent = await send(body)
  expect(sent.body).toBe(body)
  expect(new Headers(sent.headers).has('content-type')).toBe(false)
  const custom = await send(body, { 'CoNtEnT-TyPe': 'application/x-demo' })
  expect(new Headers(custom.headers).get('content-type')).toBe('application/x-demo')
  const req = new Request(config.projectUrl, sent)
  if (body === form) {
    expect((await req.formData()).get('name')).toBe('sample')
  } else if (body instanceof ReadableStream) {
    expect(sent).toHaveProperty('duplex', 'half')
    expect(new Uint8Array(await req.arrayBuffer())).toEqual(bytes)
  } else {
    const direct = new Request(config.projectUrl, { method: 'POST', body })
    expect(req.headers.get('content-type')).toBe(direct.headers.get('content-type'))
    expect(await req.arrayBuffer()).toEqual(await direct.arrayBuffer())
  }
})

it('sends a string as JSON unless the caller names another type', async () => {
  const body = JSON.stringify({ ttl: 3600 })
  const sent = await send(body)
  expect(sent.body).toBe(body)
  expect(new Headers(sent.headers).get('content-type')).toBe('application/json')
  const custom = await send('sample', { 'content-type': 'text/plain' })
  expect(new Headers(custom.headers).get('content-type')).toBe('text/plain')
})

it('lets fetch add the boundary when the caller names a multipart type', async () => {
  const sent = await send(form, { 'Content-Type': 'multipart/form-data' })
  expect((await new Request(config.projectUrl, sent).formData()).get('name')).toBe('sample')
})

it('keeps the JSON fallback for plain objects even without Blob', async () => {
  vi.stubGlobal('Blob', undefined)
  try {
    const sent = await send({ note: 'sample' } as unknown as BodyInit)
    expect(sent.body).toBe('{"note":"sample"}')
    expect(new Headers(sent.headers).get('content-type')).toBe('application/json')
  } finally {
    vi.unstubAllGlobals()
  }
})

it('keeps ordinary client writes as JSON', async () => {
  const body = { note: 'sample' }
  const fetch = vi.fn(async (_url: RequestInfo | URL, _init?: RequestInit) => new Response(null))
  await request({ ...config, fetch }, '/write', { method: 'POST', kind: 'write', body })
  const sent = fetch.mock.calls[0]![1]!
  expect(sent.body).toBe(JSON.stringify(body))
  expect(new Headers(sent.headers).get('content-type')).toBe('application/json')
})

const chunks = () => [bytes.slice(0, 2), bytes.slice(2)]
const webStream = () =>
  new ReadableStream({
    start(controller) {
      for (const chunk of chunks()) controller.enqueue(chunk)
      controller.close()
    },
  })

it.each([
  ['web stream', webStream],
  ['Node stream', () => Readable.from(chunks())],
])('never retries a partially consumed %s, even on an opted-in write', async (_, makeBody) => {
  const body = makeBody()
  const fetch = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    const reader = new Request(url, init).body!.getReader()
    await reader.read()
    reader.releaseLock()
    throw new TypeError('connection lost')
  })
  await expect(
    request({ ...config, fetch }, '/upload', {
      method: 'POST',
      kind: 'write',
      retryPolicy: 'on-idempotency-key',
      rawBody: true,
      body,
    }),
  ).rejects.toThrow('connection lost')
  expect(fetch).toHaveBeenCalledTimes(1)
})

it('sends the right type, length and bytes over a real connection', async () => {
  const seen: unknown[] = []
  const server = createServer((req, res) => {
    const parts: Uint8Array[] = []
    req.on('data', (part: Uint8Array) => parts.push(part))
    req.on('end', () => {
      const { 'content-type': type, 'content-length': length } = req.headers
      const chunked = req.headers['transfer-encoding'] === 'chunked'
      seen.push({ type, length, chunked, body: parts.flatMap((part) => [...part]) })
      res.end('ok')
    })
  })
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  try {
    const { port } = server.address() as AddressInfo
    const client = createClient({ ...config, projectUrl: `http://127.0.0.1:${port}` })
    const post = async (body: unknown, headers: Record<string, string> = {}) => {
      const init = { method: 'POST', body: body as BodyInit, headers }
      await (await client.fetchRaw('/upload', init)).text()
      return seen.pop()
    }
    const body = [...bytes]
    const type = 'image/png'
    const known = { length: '4', chunked: false, body }
    const unknown = { length: undefined, chunked: true, body }
    expect(await post(new Blob([bytes], { type }))).toEqual({ type, ...known })
    expect(await post(bytes)).toEqual({ type: undefined, ...known })
    expect(await post(webStream())).toEqual({ type: undefined, ...unknown })
    expect(await post(Readable.from(chunks()), { 'content-type': type })).toEqual({
      type,
      ...unknown,
    })
    expect(await post(webStream(), { 'content-type': type, 'content-length': '4' })).toEqual({
      type,
      ...known,
    })
  } finally {
    server.closeAllConnections()
    await new Promise((resolve) => server.close(resolve))
  }
})

it.each([
  ['a raw string', { rawBody: true, body: 'sample' }],
  ['an opted-in write', { retryPolicy: 'on-idempotency-key', body: {} }],
] as const)('reports a header fetch refuses as a network error for %s', async (_, opts) => {
  const fetch = async (url: RequestInfo | URL, init?: RequestInit) => {
    new Request(url, init)
    return new Response('ok')
  }
  await expect(
    // The short deadline leaves no room for a retry.
    request({ ...config, fetch }, '/upload', {
      ...opts,
      method: 'POST',
      kind: 'write',
      headers: { 'X-Note': 'two\nlines' },
      deadlineMs: 1,
    }),
  ).rejects.toBeInstanceOf(BarkparkNetworkError)
})

it.each(['Content-Type', 'content-type', 'CoNtEnT-TyPe'])(
  'handles multipart boundaries and explicit types alike for %s',
  async (name) => {
    const custom = await send(form, { [name]: 'application/x-demo' })
    expect(new Headers(custom.headers).get('content-type')).toBe('application/x-demo')
    const sent = await send(form, { [name]: 'multipart/form-data' })
    expect((await new Request(config.projectUrl, sent).formData()).get('name')).toBe('sample')
  },
)

it('sends a stream supplied by the hook when the caller omitted the body', async () => {
  const body = webStream()
  let sent!: RequestInit
  const client = createClient({
    ...config,
    onBeforeRequest(ctx) {
      ctx.body = body
    },
    fetch: async (_, init) => {
      sent = init!
      return new Response('ok')
    },
  })
  await client.fetchRaw('/upload', { method: 'POST' })
  expect(sent.body).toBe(body)
  expect(sent).toHaveProperty('duplex', 'half')
  expect(new Headers(sent.headers).has('content-type')).toBe(false)
})

it('replaces the default Accept header regardless of case', async () => {
  const sent = await send(bytes, { aCcEpT: 'image/png' })
  expect(new Headers(sent.headers).get('accept')).toBe('image/png')
})
