// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { describe, expect, it } from 'vitest'
import { BarkparkValidationError } from '../src/errors'
import { createPatch } from '../src/patch'
import { createTransaction } from '../src/transaction'
import type { BarkparkClientConfig, PatchBuilder } from '../src/types'

describe.each(['standalone', 'transaction'])('%s patch', (mode) => {
  async function sentPatch(build: (p: PatchBuilder) => PatchBuilder) {
    let body = ''
    const config: BarkparkClientConfig = {
      projectUrl: 'https://example.invalid',
      dataset: 'demo',
      apiVersion: '2026-04-17',
      fetch: async (_, init) => {
        body = String(init?.body)
        return Response.json({ transactionId: 'tx1', results: [{ id: 'p1' }] })
      },
    }
    if (mode === 'standalone') {
      await build(createPatch(config, 'p1', 'post')).commit()
    } else {
      await createTransaction(config).patch('p1', 'post', build).commit()
    }
    return JSON.parse(body).mutations[0].patch
  }

  it('sums repeated deltas by field and keeps inc and dec separate', async () => {
    const patch = await sentPatch((p) =>
      p.dec({ n: 6, stock: 2 }).inc({ n: 2, views: 1 }).inc({ n: 3 }).dec({ n: 1 }),
    )
    expect({ inc: patch.inc, dec: patch.dec }).toEqual({
      inc: { n: 5, views: 1 },
      dec: { n: 7, stock: 2 },
    })
  })

  it('leaves set and unset of the same field beside the summed deltas', async () => {
    const patch = await sentPatch((p) =>
      p.inc({ n: 2 }).set({ n: 10 }).inc({ n: 3 }).unset(['gone']).dec({ gone: 1 }).dec({ gone: 1 }),
    )
    expect(patch).toEqual({
      id: 'p1',
      type: 'post',
      set: { n: 10 },
      unset: ['gone'],
      inc: { n: 5 },
      dec: { gone: 2 },
    })
  })

  it('adds fractions and negative deltas, and sends a total of zero', async () => {
    const patch = await sentPatch((p) =>
      p.inc({ price: 0.1, n: 2 }).inc({ price: 0.2, n: -2 }).dec({ part: 0.5 }).dec({ part: 0.25 }),
    )
    expect(patch.inc.price).toBeCloseTo(0.3, 12)
    expect(patch.inc.n).toBe(0)
    expect(patch.dec).toEqual({ part: 0.75 })
  })

  it.each(['inc', 'dec'] as const)(
    'rejects %s overflow without applying any fields',
    async (op) => {
      const patch = await sentPatch((p) => {
        p[op]({ n: Number.MAX_VALUE })
        expect(() => p[op]({ other: 1, n: Number.MAX_VALUE })).toThrow(BarkparkValidationError)
        return p
      })
      expect(patch[op]).toEqual({ n: Number.MAX_VALUE })
    },
  )
})

const base = {
  projectUrl: 'https://example.invalid',
  dataset: 'demo',
  apiVersion: '2026-04-17',
} as const

function recorder() {
  const sent: Array<Record<string, { inc?: unknown; dec?: unknown }>[]> = []
  const fetch = async (_: RequestInfo | URL, init?: RequestInit) => {
    sent.push(JSON.parse(String(init?.body)).mutations)
    return Response.json({ transactionId: 'tx1', results: [{ id: 'p1' }] })
  }
  return { sent, fetch }
}

it('keeps two patches of one document apart, in order, inside a transaction', async () => {
  const { sent, fetch } = recorder()
  await createTransaction({ ...base, fetch })
    .patch('p1', 'post', (p) => p.inc({ n: 1 }).inc({ n: 1 }))
    .publish('p1', 'post')
    .patch('p1', 'post', (p) => p.dec({ n: 3 }).dec({ n: 1 }))
    .commit()
  expect(sent).toEqual([
    [
      { patch: { id: 'p1', type: 'post', set: {}, inc: { n: 2 } } },
      { publish: { id: 'p1', type: 'post' } },
      { patch: { id: 'p1', type: 'post', set: {}, dec: { n: 4 } } },
    ],
  ])
})

it('does not add later deltas to a commit that is already on its way', async () => {
  const { sent, fetch } = recorder()
  // An async hook makes the client encode the body after commit() has returned.
  const patch = createPatch({ ...base, fetch, onBeforeRequest: async () => {} }, 'p1', 'post')
  const first = patch.inc({ n: 1 }).dec({ stock: 1 }).commit()
  const second = patch.inc({ n: 1 }).dec({ stock: 1 }).commit()
  await Promise.all([first, second])
  expect(sent.map(([m]) => [m!.patch!.inc, m!.patch!.dec])).toEqual([
    [{ n: 1 }, { stock: 1 }],
    [{ n: 2 }, { stock: 2 }],
  ])
})

it('keeps a pending transaction separate from later deltas and patches', async () => {
  const { sent, fetch } = recorder()
  let inner!: PatchBuilder
  const tx = createTransaction({ ...base, fetch, onBeforeRequest: async () => {} })
  tx.patch('p1', 'post', (p) => (inner = p.inc({ n: 1 }).dec({ stock: 1 })))
  const first = tx.commit()
  inner.inc({ n: 1 }).dec({ stock: 1 })
  const second = tx.patch('p2', 'post', (p) => p.inc({ n: 3 })).commit()
  await Promise.all([first, second])
  expect(sent[0]).toEqual([
    { patch: { id: 'p1', type: 'post', set: {}, inc: { n: 1 }, dec: { stock: 1 } } },
  ])
  expect(sent[1]).toHaveLength(2)
})

it('keeps other operations with the deltas of their own commit', async () => {
  const { sent, fetch } = recorder()
  const p = createPatch({ ...base, fetch, onBeforeRequest: async () => {} }, 'p1', 'post')
  const first = p.set({ n: 5 }).inc({ n: 1 }).unset(['old']).commit()
  await Promise.all([first, p.set({ n: 8 }).inc({ n: 2 }).unset(['extra']).commit()])
  expect(sent[0]).toEqual([
    { patch: { id: 'p1', type: 'post', set: { n: 5 }, inc: { n: 1 }, unset: ['old'] } },
  ])
})
