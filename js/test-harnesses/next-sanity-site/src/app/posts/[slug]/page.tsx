// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// A published post, prerendered at build time from Barkpark: `next build` runs
// generateStaticParams and every page's query against the booted server.
import { notFound } from 'next/navigation'
import { PortableText, type PortableTextBlock } from 'next-sanity'

import { client } from '@/sanity/client'
import { POST_QUERY, POST_SLUGS_QUERY } from '@/sanity/queries'

type Post = { _id: string; title: string; body?: PortableTextBlock[]; publishedAt?: string }

export const dynamicParams = false

export async function generateStaticParams() {
  return client.fetch<{ slug: string }[]>(POST_SLUGS_QUERY)
}

export default async function PostPage({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params
  const post = await client.fetch<Post | null>(POST_QUERY, { slug })
  if (!post) notFound()
  return (
    <main>
      <article>
        <h1>{post.title}</h1>
        {post.publishedAt ? <time dateTime={post.publishedAt}>{post.publishedAt}</time> : null}
        {post.body ? <PortableText value={post.body} /> : null}
      </article>
    </main>
  )
}
