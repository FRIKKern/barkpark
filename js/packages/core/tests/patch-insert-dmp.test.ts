// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// patch.insert and patch.diffMatchPatch reach /v1/data/mutate in Sanity's shape:
// `insert: {before|after|replace: path, items}` and `diffMatchPatch: {path: text}`
// (api/lib/barkpark/content/mutations.ex, docs/contracts/sanity-mutate.md). These
// tests read the bytes put on the wire, for createPatch (what client.patch returns)
// and for the transaction builder's patch, and check a bad shape throws before
// any request.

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

const DMP = '@@ -1,5 +1,5 @@\n-hello\n+howdy\n'

/** Capture every mutate body; reply with a minimal valid envelope. */
function captureMutate(): Array<{ mutations: Array<{ patch: Record<string, unknown> }> }> {
  const seen: Array<{ mutations: Array<{ patch: Record<string, unknown> }> }> = []
  server.use(
    http.post(`${TEST_BASE_URL}/v1/data/mutate/:dataset`, async ({ request }) => {
      seen.push((await request.json()) as (typeof seen)[number])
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
  return seen
}

describe('patch.insert on the wire', () => {
  it.each([
    ['before', 'tags[0]'],
    ['after', 'tags[-1]'],
    ['replace', 'items[_key=="a"]'],
  ] as const)('insert(%s) sends {%s: path, items} with the path as given', async (at, path) => {
    const seen = captureMutate()
    await createPatch(config, 'p1', 'post').insert(at, path, ['x', { _key: 'k' }]).commit()

    expect(seen).toHaveLength(1)
    expect(seen[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { [at]: path, items: ['x', { _key: 'k' }] },
    })
  })

  it('composes with set in one patch', async () => {
    const seen = captureMutate()
    await createPatch(config, 'p1', 'post')
      .set({ title: 'T' })
      .insert('after', 'tags[-1]', ['x'])
      .commit()
    const patch = seen[0]!.mutations[0]!.patch
    expect(patch['set']).toEqual({ title: 'T' })
    expect(patch['insert']).toEqual({ after: 'tags[-1]', items: ['x'] })
  })
})

describe('patch.diffMatchPatch on the wire', () => {
  it('sends {path: patch text}, merging calls, keyed paths kept', async () => {
    const seen = captureMutate()
    await createPatch(config, 'p1', 'post')
      .diffMatchPatch({ body: DMP })
      .diffMatchPatch({ 'items[_key=="a"].title': DMP })
      .commit()

    expect(seen[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      diffMatchPatch: { body: DMP, 'items[_key=="a"].title': DMP },
    })
  })
})

describe('insert and diffMatchPatch inside a transaction', () => {
  it('carries both ops in the transaction envelope', async () => {
    const seen = captureMutate()
    await createTransaction(config)
      .patch('p1', 'post', (b) => b.insert('after', 'tags[-1]', ['x']))
      .patch('p2', 'post', (b) => b.diffMatchPatch({ body: DMP }), { ifMatch: 'r1' })
      .commit()

    expect(seen).toHaveLength(1)
    const [first, second] = seen[0]!.mutations
    expect(first!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { after: 'tags[-1]', items: ['x'] },
    })
    expect(second!.patch).toEqual({
      id: 'p2',
      type: 'post',
      set: {},
      diffMatchPatch: { body: DMP },
      ifMatch: 'r1',
    })
  })
})

describe('a bad shape throws BarkparkValidationError before any request', () => {
  const bad: Array<[string, (b: PatchBuilder) => PatchBuilder]> = [
    ['an unknown position', (b) => b.insert('inside' as 'after', 'tags[0]', ['x'])],
    ['an empty path', (b) => b.insert('after', '', ['x'])],
    ['non-list items', (b) => b.insert('after', 'tags[0]', 'x' as unknown as unknown[])],
    ['a system field path', (b) => b.insert('after', '_id[0]', ['x'])],
    [
      'a second insert in one patch',
      (b) => b.insert('after', 'tags[0]', ['x']).insert('before', 'tags[0]', ['y']),
    ],
    [
      'a non-object diffMatchPatch',
      (b) => b.diffMatchPatch('x' as unknown as Record<string, string>),
    ],
    ['a list diffMatchPatch', (b) => b.diffMatchPatch([DMP] as unknown as Record<string, string>)],
    [
      'a non-string patch text',
      (b) => b.diffMatchPatch({ body: 1 } as unknown as Record<string, string>),
    ],
    ['a system field diffMatchPatch', (b) => b.diffMatchPatch({ _rev: DMP })],
    ['an empty diffMatchPatch path', (b) => b.diffMatchPatch({ '': DMP })],
  ]

  it.each(bad)('createPatch: %s', (_name, build) => {
    const seen = captureMutate()
    expect(() => build(createPatch(config, 'p1', 'post'))).toThrow(BarkparkValidationError)
    expect(seen).toHaveLength(0)
  })

  it.each(bad)('transaction: %s', (_name, build) => {
    const seen = captureMutate()
    expect(() => createTransaction(config).patch('p1', 'post', build)).toThrow(
      BarkparkValidationError,
    )
    expect(seen).toHaveLength(0)
  })
})
