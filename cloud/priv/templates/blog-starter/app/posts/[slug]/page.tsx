import type { Metadata } from 'next'
import { draftMode } from 'next/headers'
import { notFound } from 'next/navigation'
import Link from 'next/link'
import type { Block } from '@barkpark/react'
import { barkparkMetadata } from '@barkpark/nextjs'
// The canonical PortableDoc skin — ONE stylesheet for the `bp-*` classes the
// renderer emits (the same one Phoenix's `/papers` reader compiles in).
import '@barkpark/react/paper-surface.css'
import { getDocBySlug, getDocById } from '../../../lib/barkpark'
import { formatDate } from '../../../lib/format-date'
import { postText, type PostTextFields } from '../../../lib/post-text'
import { DraftModePreview } from './draft-preview'
import { PortableDocSurface } from './portable-doc-surface'
import { slugOf, type SlugValue } from '../../../lib/slug'
import { refOf, type RefValue } from '../../../lib/ref'

interface Author {
  _id: string
  name: string
  slug?: SlugValue
}

interface Tag {
  _id: string
  title: string
  slug?: SlugValue
}

interface Post extends PostTextFields {
  _id: string
  _type: string
  title: string
  publishedAt?: string
  slug?: SlugValue
  // The canonical, type-keyed PortableDocument block array (Barkpark's own
  // block grammar) — rendered by `@barkpark/react`'s `PortableDoc`, NOT Sanity
  // PortableText.
  content?: Block[]
  author?: RefValue
  tags?: RefValue[]
}

export async function generateMetadata({
  params,
}: {
  params: Promise<{ slug: string }>
}): Promise<Metadata> {
  const { slug } = await params
  // Metadata always describes the PUBLISHED post — crawlers see the public page,
  // never a draft. (getDocBySlug memoizes per request, so this doesn't double-fetch.)
  const post = await getDocBySlug<Post>('post', slug, false)
  if (!post) return {}
  // barkparkMetadata builds { title, description, openGraph } from the doc —
  // publishedAt makes it an OG `article` with `publishedTime`.
  return barkparkMetadata({ ...post, excerpt: postText(post, 'excerpt') })
}

export default async function PostPage({
  params,
}: {
  params: Promise<{ slug: string }>
}) {
  const { slug } = await params
  const { isEnabled: isDraft } = await draftMode()

  const post = await getDocBySlug<Post>('post', slug, isDraft)
  if (!post) notFound()

  const authorId = refOf(post.author)
  const [author, tags] = await Promise.all([
    authorId ? getDocById<Author>('author', authorId, isDraft) : null,
    Promise.all(
      (post.tags ?? [])
        .map((t) => refOf(t))
        .filter((id): id is string => id !== undefined)
        .map((id) => getDocById<Tag>('tag', id, isDraft)),
    ).then((arr) => arr.filter((t): t is Tag => t !== null)),
  ])

  if (isDraft) {
    return <DraftModePreview initialPost={post} author={author} tags={tags} />
  }

  const excerpt = postText(post, 'excerpt')
  return (
    <article>
      <h1 className="text-4xl font-bold">{post.title}</h1>
      {formatDate(post.publishedAt) ? (
        <p className="text-sm text-slate-500">
          {formatDate(post.publishedAt)}
          {author ? (
            <>
              {' · '}
              <Link href={`/authors/${author._id}`}>{author.name}</Link>
            </>
          ) : null}
        </p>
      ) : null}
      {tags.length > 0 ? (
        <p className="flex flex-wrap gap-2 text-xs">
          {tags.map((t) => (
            <Link
              key={t._id}
              href={`/tags/${slugOf(t.slug) ?? t._id}`}
              className="rounded bg-slate-100 px-2 py-0.5 dark:bg-slate-800"
            >
              #{t.title}
            </Link>
          ))}
        </p>
      ) : null}
      {excerpt ? <p className="text-lg">{excerpt}</p> : null}
      {/*
        renderPortableDocument runs inside PortableDocSurface (SSR-rendered); only
        the mermaid diagram + asciicast mount points hydrate on the client.
      */}
      <PortableDocSurface blocks={post.content} body={postText(post, 'body')} />
    </article>
  )
}
