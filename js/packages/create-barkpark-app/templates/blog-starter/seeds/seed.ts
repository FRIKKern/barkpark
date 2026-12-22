/**
 * Seed the local Barkpark API with sample blog content.
 *
 * Usage: `pnpm seed` (requires `docker compose up -d` to be running).
 */

import { showcaseContent } from './showcase-content'
import { seed, type SeedDocument } from './write'

// A single canonical PortableDocument paragraph block — the type-keyed grammar
// `@barkpark/react`'s PortableDoc renders (NOT a Sanity `_type:'block'`). The
// flagship post below uses the full 42-type `showcaseContent`; these keep the
// other posts rendering real prose through the same renderer.
function block(text: string): Record<string, unknown> {
  return {
    type: 'paragraph',
    content: [{ type: 'text', value: text }],
  }
}

function ref(id: string): Record<string, unknown> {
  return { _type: 'reference', _ref: id }
}

const now = () => new Date().toISOString()

const live: SeedDocument[] = [
  {
    _id: 'author-alice',
    _type: 'author',
    name: 'Alice Chen',
    slug: { current: 'alice-chen' },
    bio: 'Writes about TypeScript, React, and backend systems.',
  },
  {
    _id: 'author-bob',
    _type: 'author',
    name: 'Bob Sato',
    slug: { current: 'bob-sato' },
    bio: 'Headless CMS enthusiast and PostgreSQL sympathizer.',
  },
  {
    _id: 'tag-typescript',
    _type: 'tag',
    title: 'TypeScript',
    slug: { current: 'typescript' },
    description: 'Type-safe JavaScript at scale.',
  },
  {
    _id: 'tag-nextjs',
    _type: 'tag',
    title: 'Next.js',
    slug: { current: 'nextjs' },
    description: 'App Router, RSC, and the modern React framework.',
  },
  {
    _id: 'tag-barkpark',
    _type: 'tag',
    title: 'Barkpark',
    slug: { current: 'barkpark' },
    description: 'Headless CMS with Phoenix API and Studio UI.',
  },
  {
    _id: 'post-welcome',
    _type: 'post',
    title: 'The full PortableDocument grammar',
    slug: { current: 'welcome' },
    excerpt:
      'One flagship post exercising all 42 canonical block types — headings, callouts, tables, charts, a mermaid diagram, an asciicast, and more — all rendered by @barkpark/react PortableDoc.',
    publishedAt: now(),
    author: ref('author-alice'),
    tags: [ref('tag-barkpark')],
    // The 42-type kitchen sink: proves every block type renders through the
    // canonical renderer and that mermaid + asciicast hydrate client-side.
    content: showcaseContent,
  },
  {
    _id: 'post-rsc-and-cms',
    _type: 'post',
    title: 'RSC + headless CMS',
    slug: { current: 'rsc-and-headless-cms' },
    excerpt: 'Why React Server Components pair well with Barkpark.',
    publishedAt: now(),
    author: ref('author-bob'),
    tags: [ref('tag-nextjs'), ref('tag-barkpark')],
    content: [
      block('RSC lets you fetch from Barkpark on the server, keeping the client bundle tiny.'),
      block('Cache tags fan out via revalidateTag when you mutate.'),
    ],
  },
  {
    _id: 'post-typing-queries',
    _type: 'post',
    title: 'Typing your Barkpark queries',
    slug: { current: 'typing-your-queries' },
    excerpt: 'Codegen + zod schemas for end-to-end type safety.',
    publishedAt: now(),
    author: ref('author-alice'),
    tags: [ref('tag-typescript'), ref('tag-barkpark')],
    content: [block('Run `barkpark generate` (or `npm run codegen`) to emit zod schemas and typed fetchers.')],
  },
  {
    _id: 'post-server-actions',
    _type: 'post',
    title: 'Server Actions with defineActions',
    slug: { current: 'server-actions-with-defineactions' },
    excerpt: 'A typed wrapper around createDoc, patchDoc, publish.',
    publishedAt: now(),
    author: ref('author-bob'),
    tags: [ref('tag-nextjs'), ref('tag-typescript')],
    content: [block('defineActions returns a set of safe server-side mutations for your schemas.')],
  },
  {
    _id: 'post-draft-preview',
    _type: 'post',
    title: 'Draft-mode preview with useOptimisticDocument',
    slug: { current: 'draft-mode-preview' },
    excerpt: 'Wire Next.js draft mode to the drafts perspective.',
    publishedAt: now(),
    author: ref('author-alice'),
    tags: [ref('tag-nextjs'), ref('tag-barkpark')],
    content: [
      block('Visit /api/preview to flip draftMode().enable(). The page re-fetches with perspective=drafts.'),
      block('useOptimisticDocument shows edits immediately while a server action commits them.'),
    ],
  },
  {
    _id: 'post-deploy',
    _type: 'post',
    title: 'Deploying Barkpark + Next.js',
    slug: { current: 'deploying-barkpark-and-nextjs' },
    excerpt: 'docker-compose up -d, point the Next app at the API, ship.',
    publishedAt: now(),
    author: ref('author-bob'),
    tags: [ref('tag-barkpark')],
    content: [block('Run Phoenix behind Caddy or Traefik, point BARKPARK_API_URL at it.')],
  },
]

// Left as a draft on purpose: open it in draft preview.
const drafts: SeedDocument[] = [
  {
    _id: 'post-upcoming',
    _type: 'post',
    title: 'Upcoming: richer Portable Text renderers',
    slug: { current: 'upcoming-portable-text' },
    excerpt: 'Custom marks, embed blocks, and inline author cards.',
    publishedAt: now(),
    author: ref('author-alice'),
    tags: [ref('tag-nextjs')],
    content: [block('This post is still a draft. Enter /api/preview to see it.')],
  },
]

seed({ live, drafts }).catch((err) => {
  console.error(err)
  process.exit(1)
})
