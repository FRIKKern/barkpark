// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

// A browser's URL parser reads `\` as `/` in an http(s) URL and drops tabs and
// newlines anywhere in it. So `/\evil.example` and `/\t/evil.example` load from
// evil.example, though they start with one `/` and not two. The relative-path
// check must judge the string the way the browser will read it.

import { describe, it, expect } from 'vitest'
import { imageUrl } from '../src/image-url'

const base = 'https://cdn.example.com'

// Each of these resolves to another host against any http(s) page.
const offOrigin = [
  '/\\evil.example/x.jpg',
  '/\\\\evil.example/x.jpg',
  '/\t/evil.example/x.jpg',
  '/\n/evil.example/x.jpg',
  '/\r\\evil.example/x.jpg',
  '/\t\\evil.example/x.jpg',
]

describe('imageUrl refuses relative paths a browser reads as another host', () => {
  for (const url of offOrigin) {
    const name = JSON.stringify(url)

    it(`drops ${name} as a bare string and as url`, () => {
      expect(imageUrl(url)).toBeNull()
      expect(imageUrl(url, { baseUrl: base })).toBeNull()
      expect(imageUrl({ _id: 'a1', url })).toBeNull()
    })

    it(`drops ${name} as asset.url of the reference shape`, () => {
      expect(imageUrl({ asset: { _ref: 'x', url } }, { dataset: 'production' })).toBeNull()
      expect(imageUrl({ asset: { url } }, { baseUrl: base, dataset: 'production' })).toBeNull()
    })
  }

  // Subject present: the relative branch still works, so removing it fails here.
  it('still passes a real path on our own origin', () => {
    expect(imageUrl('/media/files/a1.jpg')).toBe('/media/files/a1.jpg')
    expect(imageUrl({ _id: 'a1', url: '/media/files/a1.jpg' }, { baseUrl: base })).toBe(
      'https://cdn.example.com/media/files/a1.jpg',
    )
    expect(imageUrl({ asset: { url: '/media/a\\b.jpg' } }, { baseUrl: base })).toBe(
      'https://cdn.example.com/media/a\\b.jpg',
    )
  })
})
