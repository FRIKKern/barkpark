// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// patch.insert and patch.diffMatchPatch reach the server as Sanity's wire ops
// (`insert: {before|after|replace: path, items}`, `diffMatchPatch: {path: text}`),
// on client.patch() and inside a transaction. A bad shape throws before any
// request. The server side is pinned in api/test (mutate_path_patch_test.exs,
// mutations_diff_match_patch_test.exs).

import { describe, expect, it } from 'vitest'
import { createClient } from '../src/client'
import { BarkparkValidationError } from '../src/errors'
import type { BarkparkClientConfig, PatchBuilder } from '../src/types'

const DMP = '@@ -1,5 +1,6 @@\n hello\n+!\n'

function spyClient() {
  const bodies: Array<{ mutations: Array<{ patch: Record<string, unknown> }> }> = []
  const fetch: typeof globalThis.fetch = async (_input, init) => {
    bodies.push(JSON.parse(String(init?.body)))
    const results = [{ id: 'p1', operation: 'update', document: { _id: 'p1', _type: 'post' } }]
    return new Response(JSON.stringify({ transactionId: 'tx', results }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    })
  }
  const config: BarkparkClientConfig = {
    projectUrl: 'http://spy.local',
    dataset: 'production',
    apiVersion: '2026-04-17',
    token: 'test-token',
    fetch,
  }
  return { client: createClient(config), bodies }
}

describe('patch.insert / patch.diffMatchPatch on the wire', () => {
  const anchors: Array<['before' | 'after' | 'replace', string]> = [
    ['after', 'tags[-1]'],
    ['before', 'tags[0]'],
    ['replace', 'items[_key=="a"]'],
  ]

  it.each(anchors)('client.patch().insert(%s, %s) sends one insert op', async (at, path) => {
    const { client, bodies } = spyClient()
    await client.patch('p1', 'post').insert(at, path, ['x']).commit()
    expect(bodies[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      insert: { [at]: path, items: ['x'] },
    })
  })

  it('client.patch().diffMatchPatch() sends the patch text per path, merged across calls', async () => {
    const { client, bodies } = spyClient()
    await client
      .patch('p1', 'post')
      .diffMatchPatch({ body: DMP })
      .diffMatchPatch({ 'blocks[_key=="b1"].text': DMP })
      .commit({ ifMatch: 'rev1' })
    expect(bodies[0]!.mutations[0]!.patch).toEqual({
      id: 'p1',
      type: 'post',
      set: {},
      diffMatchPatch: { body: DMP, 'blocks[_key=="b1"].text': DMP },
      ifMatch: 'rev1',
    })
  })

  it('both ops work inside a transaction and compose with set', async () => {
    const { client, bodies } = spyClient()
    await client
      .transaction()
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

  const bad: Array<[string, (p: PatchBuilder) => PatchBuilder]> = [
    ['another position', (p) => p.insert('inside' as 'after', 'tags[0]', ['x'])],
    ['non-array items', (p) => p.insert('after', 'tags[0]', 'x' as unknown as unknown[])],
    ['an empty path', (p) => p.insert('after', '', ['x'])],
    ['a path with no field name', (p) => p.insert('after', '[0]', ['x'])],
    ['a system field', (p) => p.insert('after', '_id[0]', ['x'])],
    ['a second insert', (p) => p.insert('after', 'a[0]', ['x']).insert('before', 'b[0]', ['y'])],
    ['a non-object diffMatchPatch', (p) => p.diffMatchPatch('x' as unknown as Record<string, string>)],
    ['a non-string patch', (p) => p.diffMatchPatch({ body: 1 as unknown as string })],
    ['a system-field patch path', (p) => p.diffMatchPatch({ _rev: DMP })],
  ]

  it.each(bad)('%s throws BarkparkValidationError before any request', (_name, build) => {
    const { client, bodies } = spyClient()
    expect(() => build(client.patch('p1', 'post'))).toThrow(BarkparkValidationError)
    expect(() => client.transaction().patch('p1', 'post', build)).toThrow(
      BarkparkValidationError,
    )
    expect(bodies).toHaveLength(0)
  })
})
