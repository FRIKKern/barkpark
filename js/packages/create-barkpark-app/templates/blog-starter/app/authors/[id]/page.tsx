import type { Metadata } from 'next'
import Link from 'next/link'
import { notFound } from 'next/navigation'
import { POST_ORDER, getAllDocs, getDocById } from '../../../lib/barkpark'
import { slugOf, type SlugValue } from '../../../lib/slug'
import { refOf, type RefValue } from '../../../lib/ref'

interface Author {
  _id: string
  name?: unknown
  bio?: unknown
  slug?: SlugValue
  twitter?: unknown
}

function profileText(value: unknown) {
  return typeof value === 'string' ? value.trim() : ''
}

function authorProfile(author: Author) {
  const name = profileText(author.name)
  return {
    title: name || 'Author',
    postsTitle: name ? `Posts by ${name}` : 'Posts',
    bio: profileText(author.bio),
    handle: profileText(author.twitter).replace(/^@+/, ''),
  }
}

interface Post {
  _id: string
  title: string
  slug?: SlugValue
  excerpt?: string
  publishedAt?: string
  author?: RefValue
}

export async function generateMetadata({
  params,
}: {
  params: Promise<{ id: string }>
}): Promise<Metadata> {
  const { id } = await params
  const author = await getDocById<Author>('author', id)
  if (!author) return {}
  const { title, postsTitle, bio } = authorProfile(author)
  const description = bio || postsTitle
  return {
    title,
    description,
    openGraph: { title, description, type: 'profile' },
  }
}

export default async function AuthorPage({
  params,
}: {
  params: Promise<{ id: string }>
}) {
  const { id } = await params
  const author = await getDocById<Author>('author', id)
  if (!author) notFound()
  const { title, postsTitle, bio, handle } = authorProfile(author)

  // Every post, not one page: getDocs reads the query route's default page
  // (100 rows), so filtering it here dropped every match past the first 100.
  const allPosts = await getAllDocs<Post>('post', POST_ORDER)
  const posts = allPosts.filter((p) => refOf(p.author) === id)

  return (
    <div className="space-y-8">
      <header className="space-y-2">
        <h1 className="text-4xl font-bold">{title}</h1>
        {bio ? <p className="text-slate-600 dark:text-slate-300">{bio}</p> : null}
        {handle ? (
          <p className="text-sm text-slate-500">@{handle}</p>
        ) : null}
      </header>

      <section className="space-y-3">
        <h2 className="text-2xl font-semibold">{postsTitle}</h2>
        {posts.length === 0 ? (
          <p className="text-slate-500">No posts yet.</p>
        ) : (
          <ul className="space-y-3">
            {posts.map((post) => {
              const slug = slugOf(post.slug) ?? post._id
              return (
                <li key={post._id}>
                  <Link href={`/posts/${slug}`} className="underline">
                    {post.title}
                  </Link>
                </li>
              )
            })}
          </ul>
        )}
      </section>
    </div>
  )
}
