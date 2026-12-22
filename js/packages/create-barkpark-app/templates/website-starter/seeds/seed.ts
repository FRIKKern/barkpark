/**
 * Seed the local Barkpark API with sample content.
 *
 * Usage: `pnpm seed` (requires `docker compose up -d` to be running).
 */

import { seed, type SeedDocument } from './write'

// A single canonical PortableDocument paragraph block — the type-keyed grammar
// `@barkpark/react`'s PortableDoc renders (NOT a Sanity `_type: 'block'`).
function block(text: string): Record<string, unknown> {
  return {
    type: 'paragraph',
    content: [{ type: 'text', value: text }],
  }
}

const live: SeedDocument[] = [
  {
    _id: 'author-ada',
    _type: 'author',
    name: 'Ada Lovelace',
    slug: { current: 'ada-lovelace' },
    bio: 'Pioneer of computing and enthusiastic dog-park visitor.',
  },
  {
    _id: 'author-grace',
    _type: 'author',
    name: 'Grace Hopper',
    slug: { current: 'grace-hopper' },
    bio: 'Compiler inventor with a weakness for golden retrievers.',
  },
  {
    _id: 'page-home',
    _type: 'page',
    title: 'Welcome to Barkpark',
    slug: { current: 'home' },
    subtitle: 'A headless CMS that fits in your backpack.',
    body: [
      block(
        'Barkpark gives you a real-time content backend with a Studio UI, built on Phoenix and PostgreSQL.',
      ),
    ],
  },
  {
    _id: 'page-about',
    _type: 'page',
    title: 'About',
    slug: { current: 'about' },
    subtitle: 'Why we built Barkpark.',
    body: [
      block(
        'We missed the ergonomics of Sanity but wanted an open-source, self-hostable alternative.',
      ),
    ],
  },
  {
    _id: 'page-pricing',
    _type: 'page',
    title: 'Pricing',
    slug: { current: 'pricing' },
    subtitle: 'Free forever on your own infrastructure.',
    body: [
      block(
        'Self-host Barkpark for free. Hosted plans coming soon with SLAs and automated backups.',
      ),
    ],
  },
  {
    _id: 'post-welcome',
    _type: 'post',
    title: 'Welcome to the blog',
    slug: { current: 'welcome' },
    excerpt: 'First post on a shiny new Barkpark site.',
    publishedAt: new Date().toISOString(),
    author: { _ref: 'author-ada', _type: 'reference' },
    tags: ['meta', 'launch'],
    content: [
      block('Hello world. This post was seeded via the mutate API.'),
    ],
  },
  {
    _id: 'post-rsc',
    _type: 'post',
    title: 'RSC and headless CMS',
    slug: { current: 'rsc-and-headless-cms' },
    excerpt: 'Server Components + Barkpark = happy cache.',
    publishedAt: new Date().toISOString(),
    author: { _ref: 'author-grace', _type: 'reference' },
    tags: ['nextjs', 'architecture'],
    content: [
      block(
        'React Server Components let you fetch from Barkpark without shipping the client to the browser.',
      ),
    ],
  },
  {
    _id: 'post-ga',
    _type: 'post',
    title: 'Going to GA',
    slug: { current: 'going-to-ga' },
    excerpt: 'What changes when Barkpark hits 1.0.',
    publishedAt: new Date().toISOString(),
    author: { _ref: 'author-ada', _type: 'reference' },
    tags: ['roadmap'],
    content: [
      block('API stability, migration tools, and a documented upgrade path.'),
    ],
  },
]

seed({ live }).catch((err) => {
  console.error(err)
  process.exit(1)
})
