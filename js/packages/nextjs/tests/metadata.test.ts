// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { describe, it, expect } from 'vitest'
import { barkparkMetadata } from '../src/metadata'

describe('barkparkMetadata', () => {
  it('builds an OG article with publishedTime from a dated doc', () => {
    const md = barkparkMetadata({
      title: 'Hello',
      excerpt: 'A summary',
      publishedAt: '2026-01-02T00:00:00Z',
      _type: 'post',
    })
    expect(md.title).toBe('Hello')
    expect(md.description).toBe('A summary')
    expect(md.openGraph).toMatchObject({
      type: 'article',
      title: 'Hello',
      description: 'A summary',
      publishedTime: '2026-01-02T00:00:00Z',
    })
  })

  it('is an OG website (no publishedTime) when the doc has no publishedAt', () => {
    const md = barkparkMetadata({ title: 'About', description: 'The about page' })
    expect(md.openGraph).toMatchObject({ type: 'website', title: 'About' })
    expect('publishedTime' in (md.openGraph as Record<string, unknown>)).toBe(false)
  })

  it('falls back title→name and description→excerpt→description', () => {
    expect(barkparkMetadata({ name: 'Ada' }).title).toBe('Ada')
    expect(barkparkMetadata({ description: 'd' }).description).toBe('d')
    expect(barkparkMetadata({ excerpt: 'e', description: 'd' }).description).toBe('e')
  })

  it('uses the name on the page and share cards when the title is empty', () => {
    const md = barkparkMetadata({ title: '', name: 'Ada' })
    expect(md.title).toBe('Ada')
    expect(md.openGraph).toMatchObject({ title: 'Ada' })
    expect(md.twitter).toEqual({ card: 'summary', title: 'Ada' })
  })

  it('uses the name when the title contains only spaces', () => {
    expect(barkparkMetadata({ title: '   ', name: 'Ada' }).title).toBe('Ada')
  })

  it('omits the title and Twitter card when the only title is blank', () => {
    const md = barkparkMetadata({ title: '  ' })
    expect(md).not.toHaveProperty('title')
    expect(md.openGraph).not.toHaveProperty('title')
    expect(md).not.toHaveProperty('twitter')
  })

  it.each(['', '  '])('keeps an explicit blank override %j', (title) => {
    expect(barkparkMetadata({ title: 'About' }, { title })).toEqual({
      title,
      openGraph: { type: 'website', title },
      twitter: { card: 'summary', title },
    })
  })

  describe.each([{ eng: 'Hi' }, 42, null])('non-text value %j', (value) => {
    // Fetched documents can have a different shape from the declared one.
    const field = value as unknown as string

    it('skips a non-text SEO title', () => {
      expect(barkparkMetadata({ seo: { title: field }, title: 'About' }).title).toBe('About')
    })

    it('skips a non-text document title', () => {
      expect(barkparkMetadata({ title: field, name: 'Ada' }).title).toBe('Ada')
    })

    it('omits a non-text name', () => {
      expect(barkparkMetadata({ name: field })).not.toHaveProperty('title')
    })
  })

  it('omits the title when the name is blank and no other title exists', () => {
    expect(barkparkMetadata({ name: '  ' })).not.toHaveProperty('title')
  })

  it('keeps surrounding spaces in nonblank titles except for the SEO title', () => {
    const title = '  About  '
    expect(barkparkMetadata({}, { title }).title).toBe(title)
    expect(barkparkMetadata({ seo: { title } }).title).toBe('About')
    expect(barkparkMetadata({ title }).title).toBe(title)
    expect(barkparkMetadata({ name: title }).title).toBe(title)
  })

  it('uses the document description for the page and share cards when the excerpt is blank', () => {
    const md = barkparkMetadata({ title: 'About', excerpt: '   ', description: '  Our story  ' })
    expect(md.description).toBe('Our story')
    expect(md.openGraph).toMatchObject({ description: 'Our story' })
    expect(md.twitter).toMatchObject({ description: 'Our story' })
  })

  it('overrides win over doc fields', () => {
    const md = barkparkMetadata(
      { title: 'Doc title', excerpt: 'Doc desc' },
      { title: '#tag', description: 'Override desc' },
    )
    expect(md.title).toBe('#tag')
    expect(md.description).toBe('Override desc')
  })

  it('omits blank/whitespace description (never emits "")', () => {
    const md = barkparkMetadata({ title: 'T', excerpt: '   ' })
    expect(md.description).toBeUndefined()
    expect('description' in (md.openGraph as Record<string, unknown>)).toBe(false)
  })

  it('degrades gracefully on a null/undefined doc', () => {
    expect(barkparkMetadata(null)).toEqual({ openGraph: { type: 'website' } })
    expect(barkparkMetadata(undefined)).toEqual({ openGraph: { type: 'website' } })
  })

  it('prefers seo.title and seo.description over the plain fields; a blank seo field is skipped', () => {
    const md = barkparkMetadata({
      title: 'Plain title',
      excerpt: 'Plain excerpt',
      seo: { title: 'SEO title', description: 'SEO description' },
    })
    expect(md.title).toBe('SEO title')
    expect(md.description).toBe('SEO description')
    expect(md.openGraph).toMatchObject({ title: 'SEO title', description: 'SEO description' })

    const blank = barkparkMetadata({
      title: 'Plain',
      excerpt: 'Ex',
      seo: { title: '  ', description: '' },
    })
    expect(blank.title).toBe('Plain')
    expect(blank.description).toBe('Ex')

    const overridden = barkparkMetadata({ seo: { title: 'SEO' } }, { title: 'Override' })
    expect(overridden.title).toBe('Override')
  })

  it('an override image yields openGraph.images and a summary_large_image twitter card', () => {
    const image = { url: 'https://cdn.example/share.png', width: 1200, height: 630, alt: 'Cover' }
    const md = barkparkMetadata({ title: 'T', excerpt: 'D' }, { image })
    expect((md.openGraph as Record<string, unknown>).images).toEqual([image])
    expect(md.twitter).toEqual({
      card: 'summary_large_image',
      title: 'T',
      description: 'D',
      images: [image],
    })

    const fromString = barkparkMetadata({ title: 'T' }, { image: 'https://cdn.example/a.png' })
    expect((fromString.openGraph as Record<string, unknown>).images).toEqual([
      'https://cdn.example/a.png',
    ])
  })

  it('no image gives no images key and a summary card only when a title exists', () => {
    const md = barkparkMetadata({ title: 'T' })
    expect('images' in (md.openGraph as Record<string, unknown>)).toBe(false)
    expect(md.twitter).toEqual({ card: 'summary', title: 'T' })

    const blankImage = barkparkMetadata({ title: 'T' }, { image: '   ' })
    expect('images' in (blankImage.openGraph as Record<string, unknown>)).toBe(false)
    expect(blankImage.twitter).toEqual({ card: 'summary', title: 'T' })

    expect('twitter' in barkparkMetadata({ excerpt: 'only words' })).toBe(false)
  })
})
