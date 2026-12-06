// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The post index, read on every request: the served site, not only the build,
// talks to Barkpark.
import Link from 'next/link'

import { client } from '@/sanity/client'
import { POSTS_QUERY } from '@/sanity/queries'

export const dynamic = 'force-dynamic'

type PostSummary = { _id: string; title: string; slug: string; publishedAt?: string }

export default async function IndexPage() {
  const posts = await client.fetch<PostSummary[]>(POSTS_QUERY, {}, { cache: 'no-store' })
  return (
    <main>
      <h1>Posts</h1>
      <ul>
        {posts.map((post) => (
          <li key={post._id}>
            <Link href={`/posts/${post.slug}`}>{post.title}</Link>
          </li>
        ))}
      </ul>
    </main>
  )
}
