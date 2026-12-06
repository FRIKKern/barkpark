// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
import { defineQuery } from 'next-sanity'

export const POSTS_QUERY = defineQuery(
  `*[_type == "post" && defined(slug.current)] | order(publishedAt desc) { _id, title, "slug": slug.current, publishedAt }`,
)

export const POST_SLUGS_QUERY = defineQuery(
  `*[_type == "post" && defined(slug.current)] { "slug": slug.current }`,
)

export const POST_QUERY = defineQuery(
  `*[_type == "post" && slug.current == $slug][0] { _id, title, body, publishedAt }`,
)
