// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import type { Metadata } from 'next'

/**
 * Minimal shape `barkparkMetadata` reads off a Barkpark document. Every field is
 * optional — a partial or `null` document degrades gracefully to an empty
 * `Metadata` object rather than throwing. Field names follow the conventions the
 * starter schemas use (`title`/`name` for the heading, `excerpt`/`description`
 * for the summary, `publishedAt` for article dates, and the desk's `seo` object
 * for search-specific words).
 */
export interface BarkparkMetadataDoc {
  seo?: { title?: string; description?: string }
  title?: string
  name?: string
  excerpt?: string
  description?: string
  publishedAt?: string
  _type?: string
}

/** A share image: a URL, or a URL with its size and alt text. */
export type BarkparkMetadataImage =
  | string
  | { url: string; width?: number; height?: number; alt?: string }

/** Per-call overrides that win over the document's own fields. */
export interface BarkparkMetadataOverrides {
  title?: string
  description?: string
  /** Share image for Open Graph and the Twitter card. */
  image?: BarkparkMetadataImage
}

/**
 * Build a Next.js {@link Metadata} object from a Barkpark document — the SEO /
 * Open Graph boilerplate (`{ title, description, openGraph, twitter }`) that pages
 * otherwise hand-roll in every `generateMetadata`. Pure and framework-safe (no
 * server-only imports), so it lives on the package root.
 *
 * - A title override wins even when blank. Otherwise use the first nonblank
 *   string in `doc.seo.title`, `doc.title`, `doc.name` order, or omit the title.
 *   Only the SEO title is trimmed.
 * - Description falls back `override.description → doc.seo.description →
 *   doc.excerpt → doc.description`, trimmed; blank/whitespace collapses to
 *   `undefined` (omitted, never `""`).
 * - Open Graph `type` is `'article'` when the doc carries a `publishedAt` (then
 *   `publishedTime` is set too), otherwise `'website'`.
 * - `override.image` (blank skipped) sets `openGraph.images` and a
 *   `summary_large_image` Twitter card with the same title, description and
 *   image. Without an image, a doc with a title gets a `summary` card and no
 *   `images` key.
 * - A missing/`null` doc with no overrides yields `{ openGraph: { type: 'website' } }`.
 */
export function barkparkMetadata(
  doc: BarkparkMetadataDoc | null | undefined,
  overrides: BarkparkMetadataOverrides = {},
): Metadata {
  const seo = doc?.seo
  const title =
    typeof overrides.title === 'string'
      ? overrides.title
      : (typeof seo?.title === 'string' && seo.title.trim()) ||
        [doc?.title, doc?.name].find((value) => typeof value === 'string' && value.trim())
  const description =
    (
      overrides.description ??
      (seo?.description?.trim() || doc?.excerpt?.trim() || doc?.description)
    )?.trim() || undefined
  const image = overrides.image
  const imageUrl = typeof image === 'string' ? image : image?.url
  const images = image && imageUrl?.trim() ? [image] : undefined
  const publishedTime =
    typeof doc?.publishedAt === 'string' && doc.publishedAt.length > 0 ? doc.publishedAt : undefined

  const common = {
    ...(title !== undefined ? { title } : {}),
    ...(description !== undefined ? { description } : {}),
  }

  const media = images ? { images } : {}
  const openGraph: NonNullable<Metadata['openGraph']> =
    publishedTime !== undefined
      ? { ...common, ...media, type: 'article', publishedTime }
      : { ...common, ...media, type: 'website' }

  const twitter: Metadata['twitter'] = images
    ? { card: 'summary_large_image', ...common, images }
    : title !== undefined
      ? { card: 'summary', ...common }
      : undefined

  return { ...common, openGraph, ...(twitter ? { twitter } : {}) }
}
