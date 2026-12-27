// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { expect, it, vi } from 'vitest'
import { createClient } from '../src/client'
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

it('never retries a partially consumed stream, even on an opted-in write', async () => {
  const body = new ReadableStream({
    start(controller) {
      controller.enqueue(bytes.slice(0, 2))
      controller.enqueue(bytes.slice(2))
      controller.close()
    },
  })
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
