// SPDX-License-Identifier: Apache-2.0
// Sanity's positional insert and diffMatchPatch reach the mutate envelope, from
// client.patch() and from a transaction's patch, in the shapes the server
// applies (api mutate_path_patch_test.exs and mutations_diff_match_patch_test.exs).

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
import { BarkparkValidationError } from '../src/errors'
import type { ApiVersion, BarkparkDocument, MutateEnvelope, PatchBuilder } from '../src/types'

beforeAll(() => server.listen({ onUnhandledRequest: 'error' }))
afterEach(() => {
  server.resetHandlers()
  resetFixtures()
})
afterAll(() => server.close())

const client = createClient({
  projectUrl: TEST_BASE_URL,
  dataset: TEST_DATASET,
  apiVersion: TEST_API_VERSION as ApiVersion,
  token: 'test-token',
})

const PATCH_TEXT = '@@ -1,5 +1,6 @@\n hello\n+!\n'

// Records every mutate body; answers one result per mutation.
function spy(): Array<{ mutations: Array<Record<string, Record<string, unknown>>> }> {
  const seen: Array<{ mutations: Array<Record<string, Record<string, unknown>>> }> = []
  server.use(
    http.post(`${TEST_BASE_URL}/v1/data/mutate/:dataset`, async ({ request }) => {
      const body = (await request.json()) as (typeof seen)[number]
      seen.push(body)
      const env: MutateEnvelope = {
        transactionId: TEST_TX_ID,
        results: body.mutations.map(() => ({
          id: 'p1',
          operation: 'update' as const,
          document: { _id: 'p1', _type: 'post' } as BarkparkDocument,
        })),
      }
      return HttpResponse.json(env, { status: 200 })
    }),
  )
  return seen
}

describe('patch.insert', () => {
  it.each([
    ['before', 'tags[0]'],
    ['after', 'tags[-1]'],
    ['replace', 'body[_key=="a"]'],
  ] as const)('sends insert %s at %s', async (at, path) => {
    const seen = spy()
    await client.patch('p1', 'post').insert(at, path, ['x']).commit()
    expect(seen[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { [at]: path, items: ['x'] },
    })
  })

  it('composes with set and ifMatch in one patch', async () => {
    const seen = spy()
    await client
      .patch('p1', 'post')
      .set({ title: 'T' })
      .insert('after', 'tags[-1]', [{ _key: 'k', v: 1 }])
      .commit({ ifMatch: 'rev1' })
    expect(seen[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: { title: 'T' },
      insert: { after: 'tags[-1]', items: [{ _key: 'k', v: 1 }] },
      ifMatch: 'rev1',
    })
  })
})

describe('patch.diffMatchPatch', () => {
  it('sends {path: patch text}, merging repeated calls', async () => {
    const seen = spy()
    await client
      .patch('p1', 'post')
      .diffMatchPatch({ body: PATCH_TEXT })
      .diffMatchPatch({ 'seo.metaTitle': PATCH_TEXT })
      .commit()
    expect(seen[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      diffMatchPatch: { body: PATCH_TEXT, 'seo.metaTitle': PATCH_TEXT },
    })
  })
})

describe('inside a transaction', () => {
  it('sends insert and diffMatchPatch on the patch mutation', async () => {
    const seen = spy()
    await client
      .transaction()
      .patch('p1', 'post', (p) =>
        p.insert('after', 'tags[-1]', ['x']).diffMatchPatch({ body: PATCH_TEXT }),
      )
      .patch('p2', 'post', (p) => p.insert('replace', 'body[_key=="a"]', [{ _key: 'b' }]))
      .commit()
    expect(seen[0]!.mutations).toEqual([
      {
        patch: {
          id: 'p1',
          type: 'post',
          set: {},
          insert: { after: 'tags[-1]', items: ['x'] },
          diffMatchPatch: { body: PATCH_TEXT },
        },
      },
      {
        patch: {
          id: 'p2',
          type: 'post',
          set: {},
          insert: { replace: 'body[_key=="a"]', items: [{ _key: 'b' }] },
        },
      },
    ])
  })
})

describe('a bad shape throws before any request', () => {
  const bad: Array<[string, (p: PatchBuilder) => unknown]> = [
    ['an unknown position', (p) => p.insert('middle' as unknown as 'after', 'tags[0]', ['x'])],
    ['an empty path', (p) => p.insert('after', '', ['x'])],
    ['a non-string path', (p) => p.insert('after', 3 as unknown as string, ['x'])],
    ['items that are not a list', (p) => p.insert('after', 'tags[0]', 'x' as unknown as [])],
    [
      'a second insert',
      (p) => p.insert('after', 'tags[0]', ['x']).insert('before', 'tags[0]', ['y']),
    ],
    [
      'a non-object diffMatchPatch',
      (p) => p.diffMatchPatch('x' as unknown as Record<string, string>),
    ],
    ['a list diffMatchPatch', (p) => p.diffMatchPatch([] as unknown as Record<string, string>)],
    ['a non-string patch text', (p) => p.diffMatchPatch({ body: 1 as unknown as string })],
  ]

  it.each(bad)('%s, from client.patch()', (_name, build) => {
    const seen = spy()
    expect(() => build(client.patch('p1', 'post'))).toThrow(BarkparkValidationError)
    expect(seen).toHaveLength(0)
  })

  it.each(bad)('%s, inside a transaction', (_name, build) => {
    const seen = spy()
    const tx = client.transaction()
    expect(() =>
      tx.patch('p1', 'post', (p) => {
        build(p)
        return p
      }),
    ).toThrow(BarkparkValidationError)
    expect(seen).toHaveLength(0)
  })

  it('an empty diffMatchPatch alone leaves nothing to commit', async () => {
    const seen = spy()
    await expect(client.patch('p1', 'post').diffMatchPatch({}).commit()).rejects.toThrow(
      BarkparkValidationError,
    )
    expect(seen).toHaveLength(0)
  })
})
