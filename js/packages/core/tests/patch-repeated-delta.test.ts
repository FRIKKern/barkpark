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
