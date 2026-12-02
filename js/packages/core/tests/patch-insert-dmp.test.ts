// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// patch.insert and patch.diffMatchPatch reach /v1/data/mutate in the shape the
// server applies (docs/contracts/sanity-mutate.md): `insert: {before|after|replace:
// path, items}` with one anchor, and `diffMatchPatch: {path: patch text}`. These
// read the bytes put on the wire, and check a bad shape throws before any request.

import { afterAll, afterEach, beforeAll, describe, expect, it } from 'vitest'
import { http, HttpResponse } from 'msw'
import { server } from './fixtures/server'
import {
  TEST_API_VERSION,
  TEST_BASE_URL,
  TEST_DATASET,
  TEST_TX_ID,
  resetFixtures,
} from './fixtures/handlers'
import { createPatch } from '../src/patch'
import { createTransaction } from '../src/transaction'
import { BarkparkValidationError } from '../src/errors'
import type { ApiVersion, BarkparkClientConfig, MutateEnvelope, PatchBuilder } from '../src/types'

beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))
afterEach(() => {
  server.resetHandlers()
  resetFixtures()
})
afterAll(() => server.close())

const config: BarkparkClientConfig = {
  projectUrl: TEST_BASE_URL,
  dataset: TEST_DATASET,
  apiVersion: TEST_API_VERSION as ApiVersion,
  token: 'test-token',
}

const DMP = '@@ -1,5 +1,5 @@\n-Hello\n+Howdy\n'

type Sent = { mutations: Array<{ patch: Record<string, unknown> }> }

/** Record every mutate body; reply with a minimal valid envelope. */
function capture(): Sent[] {
  const sent: Sent[] = []
  server.use(
    http.post(`${TEST_BASE_URL}/v1/data/mutate/:dataset`, async ({ request }) => {
      sent.push((await request.json()) as Sent)
      const env: MutateEnvelope = {
        transactionId: TEST_TX_ID,
        results: [
          {
            id: 'p1',
            operation: 'update',
            document: {
              _id: 'p1',
              _type: 'post',
              _rev: 'ffffffffffffffffffffffffffffffff',
              _draft: false,
              _publishedId: 'p1',
              _createdAt: '2026-04-18T00:00:00.000Z',
              _updatedAt: '2026-04-18T00:00:00.000Z',
            },
          },
        ],
      }
      return HttpResponse.json(env, { status: 200 })
    }),
  )
  return sent
}

describe('patch.insert', () => {
  it.each([
    ['after', 'tags[-1]'],
    ['before', 'tags[0]'],
    ['replace', 'items[_key=="a"]'],
  ] as const)('sends insert {%s: path, items} as is', async (at, path) => {
    const sent = capture()
    await createPatch(config, 'p1', 'post').insert(at, path, ['x', { _key: 'k' }]).commit()
    const patch = sent[0]!.mutations[0]!.patch
    expect(patch.insert).toEqual({ [at]: path, items: ['x', { _key: 'k' }] })
    expect(patch).toMatchObject({ id: 'p1', type: 'post' })
  })

  it('works inside a transaction, beside diffMatchPatch', async () => {
    const sent = capture()
    await createTransaction(config)
      .patch('p1', 'post', (p) =>
        p.insert('after', 'items[_key=="a"]', [{ _key: 'b' }]).diffMatchPatch({ body: DMP }),
      )
      .commit()
    expect(sent[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { after: 'items[_key=="a"]', items: [{ _key: 'b' }] },
      diffMatchPatch: { body: DMP },
    })
  })
})

describe('patch.diffMatchPatch', () => {
  it('sends {path: patch text}, merging calls', async () => {
    const sent = capture()
    await createPatch(config, 'p1', 'post')
      .diffMatchPatch({ body: DMP })
      .diffMatchPatch({ 'seo.title': DMP })
      .commit()
    expect(sent[0]!.mutations[0]!.patch.diffMatchPatch).toEqual({ body: DMP, 'seo.title': DMP })
  })
})

describe('a bad shape throws BarkparkValidationError before any request', () => {
  const bad: Array<[string, (p: PatchBuilder) => unknown]> = [
    ['an unknown anchor', (p) => p.insert('middle' as 'after', 'tags[0]', ['x'])],
    ['items not a list', (p) => p.insert('after', 'tags[0]', 'x' as unknown as unknown[])],
    ['an empty path', (p) => p.insert('after', '', ['x'])],
    ['a system field', (p) => p.insert('after', '_id', ['x'])],
    ['two inserts in one patch', (p) => p.insert('after', 'a[0]', [1]).insert('before', 'b[0]', [2])],
    ['a non-object dmp', (p) => p.diffMatchPatch('x' as unknown as Record<string, string>)],
    ['a non-string dmp', (p) => p.diffMatchPatch({ body: 1 as unknown as string })],
    ['a dmp on a system field', (p) => p.diffMatchPatch({ _rev: DMP })],
  ]

  it.each(bad)('%s, in createPatch and in a transaction', (_name, build) => {
    const sent = capture()
    expect(() => build(createPatch(config, 'p1', 'post'))).toThrow(BarkparkValidationError)
    expect(() => createTransaction(config).patch('p1', 'post', (p) => void build(p))).toThrow(
      BarkparkValidationError,
    )
    expect(sent).toHaveLength(0)
  })
})
