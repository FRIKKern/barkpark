// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// CAPABILITY: `barkparkFetch({ groq, params })` runs a GROQ query against
// `/v1/data/groq/{ds}` and resolves to its `result`, cached under the dataset
// tag plus the caller's tags — the read a site ported from sanityFetch sends.

import { describe, it, expect, beforeEach, vi } from 'vitest'

const { draftModeMock } = vi.hoisted(() => ({
  draftModeMock: vi.fn(async () => ({ isEnabled: false })),
}))
vi.mock('next/headers', () => ({
  draftMode: draftModeMock,
}))

import { BarkparkValidationError } from '@barkpark/core'
import { barkparkFetch } from '../src/server/index'
import type { BarkparkServerConfig } from '../src/server/index'

function makeCfg(extra?: Partial<BarkparkServerConfig>): BarkparkServerConfig {
  // unsafe cast — test fake client supplies only what server core reads
  return {
    client: {
      config: {
        projectUrl: 'http://localhost:4000',
        dataset: 'production',
        apiVersion: '2026-01-01',
      },
    } as unknown as BarkparkServerConfig['client'],
    serverToken: 's-tok-123',
    ...extra,
  }
}

function groqResponse(result: unknown): Response {
  return new Response(JSON.stringify({ result, ms: 1, syncTags: [] }), { status: 200 })
}

function mockFetch(result: unknown) {
  return vi.spyOn(globalThis, 'fetch').mockResolvedValue(groqResponse(result))
}

beforeEach(() => {
  draftModeMock.mockReset()
  draftModeMock.mockResolvedValue({ isEnabled: false })
  vi.restoreAllMocks()
})

describe('barkparkFetch — groq', () => {
  it('targets the scoped groq path with the query and JSON-encoded params', async () => {
    const fetchSpy = mockFetch([])
    await barkparkFetch(makeCfg({ workspace: 'acme', project: 'blog' }), {
      groq: '*[_type == "post" && slug.current == $slug]',
      params: { slug: 'a b&c', n: 3 },
    })
    const url = new URL(fetchSpy.mock.calls[0]![0] as string)
    expect(url.origin + url.pathname).toBe(
      'http://localhost:4000/w/acme/p/blog/v1/data/groq/production',
    )
    expect(url.searchParams.get('query')).toBe('*[_type == "post" && slug.current == $slug]')
    expect(url.searchParams.get('$slug')).toBe('"a b&c"')
    expect(url.searchParams.get('$n')).toBe('3')
    expect(url.searchParams.get('returnQuery')).toBe('false')
    expect(url.searchParams.has('perspective')).toBe(false)
  })

  it('resolves to the result, not the envelope', async () => {
    mockFetch([{ _id: 'p1', title: 'Hello' }])
    const out = await barkparkFetch(makeCfg(), { groq: '*[_type=="post"]', params: {} })
    expect(out).toEqual([{ _id: 'p1', title: 'Hello' }])
  })

  it('caches with force-cache under the dataset _all tag plus caller tags only', async () => {
    const fetchSpy = mockFetch([])
    await barkparkFetch(makeCfg(), { groq: '*[_type=="post"]', type: 'post', tags: ['posts'] })
    const init = fetchSpy.mock.calls[0]![1] as RequestInit & { next?: { tags?: string[] } }
    expect(init.cache).toBe('force-cache')
    expect(init.next?.tags).toEqual(['bp:ds:production:_all', 'posts'])
  })

  it('keeps the dataset fallback when GROQ syncTags are supplied', async () => {
    const fetchSpy = mockFetch([])
    const syncTags = ['bp:ds:production:doc:p1', 's1:opaque']
    await barkparkFetch(makeCfg(), { groq: '*[_id == "p1"][0]', syncTags })
    const init = fetchSpy.mock.calls[0]![1] as RequestInit & { next?: { tags?: string[] } }
    expect(init.next?.tags).toEqual(['bp:ds:production:_all', ...syncTags])
  })

  it('keeps the scoped dataset fallback when flat doc and type syncTags are supplied', async () => {
    // Retargeted refs (author-> a1 -> a2) and capped tag lists make earlier
    // syncTags incomplete; scoped `_all` must still revalidate this read.
    const fetchSpy = mockFetch([])
    const syncTags = [
      'bp:ds:production:_all',
      'bp:ds:production:type:post',
      'bp:ws:acme:p:blog:ds:production:doc:a1',
    ]
    await barkparkFetch(makeCfg({ workspace: 'acme', project: 'blog' }), {
      groq: '*[_type == "post"]{author->}',
      syncTags,
    })
    const init = fetchSpy.mock.calls[0]![1] as RequestInit & { next?: { tags?: string[] } }
    expect(init.next?.tags).toEqual(['bp:ws:acme:p:blog:ds:production:_all', ...syncTags])
  })

  it('uses no-store, no tags and the drafts perspective in draft mode', async () => {
    draftModeMock.mockResolvedValue({ isEnabled: true })
    const fetchSpy = mockFetch([])
    await barkparkFetch(makeCfg(), { groq: '*[_type=="post"]', tags: ['posts'] })
    const [rawUrl, rawInit] = fetchSpy.mock.calls[0]!
    const init = rawInit as RequestInit & { next?: unknown }
    expect(init.cache).toBe('no-store')
    expect(init.next).toBeUndefined()
    expect(new URL(rawUrl as string).searchParams.get('perspective')).toBe('drafts')
  })

  it('refuses groq with id or query before any fetch', async () => {
    const fetchSpy = mockFetch([])
    await expect(
      barkparkFetch(makeCfg(), { groq: '*', type: 'post', id: 'p1' }),
    ).rejects.toBeInstanceOf(BarkparkValidationError)
    await expect(
      barkparkFetch(makeCfg(), { groq: '*', query: { filters: [] } as never }),
    ).rejects.toBeInstanceOf(BarkparkValidationError)
    expect(fetchSpy).not.toHaveBeenCalled()
  })
})
