// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// patch.insert and patch.diffMatchPatch reach /v1/data/mutate in Sanity's shape
// (docs/contracts/sanity-mutate.md): `insert: {before|after|replace: path, items}`
// and `diffMatchPatch: {path: patch_toText}`, from a standalone patch and from a
// transaction's patch. A bad shape throws before any request.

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
import { createClient } from '../src/client'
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
type DmpArg = Record<string, string>

/** Record every mutate body; reply with a minimal valid envelope. */
function captureMutate(): Array<{ mutations: Array<{ patch: Record<string, unknown> }> }> {
  const bodies: Array<{ mutations: Array<{ patch: Record<string, unknown> }> }> = []
  server.use(
    http.post(`${TEST_BASE_URL}/v1/data/mutate/:dataset`, async ({ request }) => {
      bodies.push((await request.json()) as (typeof bodies)[number])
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
  return bodies
}

describe('patch.insert / patch.diffMatchPatch on the wire', () => {
  it.each([
    ['before', 'tags[0]'],
    ['after', 'tags[-1]'],
    ['replace', 'items[_key=="a"]'],
  ] as const)('client.patch().insert(%s) sends {%s: path, items}', async (at, path) => {
    const bodies = captureMutate()
    await createClient(config).patch('p1', 'post').insert(at, path, ['x', { _key: 'k' }]).commit()
    expect(bodies[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { [at]: path, items: ['x', { _key: 'k' }] },
    })
  })

  it('client.patch().diffMatchPatch() sends {path: patch text}, merged across calls', async () => {
    const bodies = captureMutate()
    await createClient(config)
      .patch('p1', 'post')
      .diffMatchPatch({ body: DMP })
      .diffMatchPatch({ 'blocks[_key=="b1"].text': DMP })
      .commit()
    expect(bodies[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      diffMatchPatch: { body: DMP, 'blocks[_key=="b1"].text': DMP },
    })
  })

  it('both ops work inside a transaction, next to the other patch ops', async () => {
    const bodies = captureMutate()
    await createTransaction(config)
      .patch('p1', 'post', (p) =>
        p.set({ title: 'T' }).insert('after', 'tags[-1]', ['x']).diffMatchPatch({ body: DMP }),
      )
      .commit()
    expect(bodies[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: { title: 'T' },
      insert: { after: 'tags[-1]', items: ['x'] },
      diffMatchPatch: { body: DMP },
    })
  })

  it('an insert-only or dmp-only transaction patch is not refused as empty', async () => {
    const bodies = captureMutate()
    await createTransaction(config)
      .patch('p1', 'post', (p) => p.insert('before', 'tags[0]', ['a']))
      .patch('p2', 'post', (p) => p.diffMatchPatch({ body: DMP }))
      .commit()
    expect(bodies[0]!.mutations.map((m) => Object.keys(m.patch).sort())).toEqual([
      ['id', 'insert', 'set', 'type'],
      ['diffMatchPatch', 'id', 'set', 'type'],
    ])
  })
})

describe('a bad shape throws BarkparkValidationError before any request', () => {
  const bad: Array<[string, (p: PatchBuilder) => PatchBuilder]> = [
    ['an unknown position', (p) => p.insert('inside' as unknown as 'after', 'tags[0]', ['x'])],
    ['an empty path', (p) => p.insert('after', '', ['x'])],
    ['non-array items', (p) => p.insert('after', 'tags[0]', 'x' as unknown as unknown[])],
    [
      'a second insert in one patch',
      (p) => p.insert('after', 'tags[0]', ['x']).insert('before', 'tags[0]', ['y']),
    ],
    ['a non-object diffMatchPatch', (p) => p.diffMatchPatch('x' as unknown as DmpArg)],
    ['an array diffMatchPatch', (p) => p.diffMatchPatch([DMP] as unknown as DmpArg)],
    ['a non-string patch', (p) => p.diffMatchPatch({ body: 1 } as unknown as DmpArg)],
  ]

  it.each(bad)('%s (standalone and in a transaction)', (_name, build) => {
    let calls = 0
    server.use(
      http.post(`${TEST_BASE_URL}/v1/data/mutate/:dataset`, () => {
        calls += 1
        return HttpResponse.json({}, { status: 500 })
      }),
    )
    expect(() => build(createPatch(config, 'p1', 'post'))).toThrow(BarkparkValidationError)
    expect(() => createTransaction(config).patch('p1', 'post', build)).toThrow(
      BarkparkValidationError,
    )
    expect(calls).toBe(0)
  })
})
