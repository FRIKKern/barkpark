// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// next-sanity's defineLive against a booted Barkpark, headless (#23091, #24101).
// Run with `node --conditions=react-server` (package script `site:live-check`)
// on Node >= 22.15, the first 22.x with `module.registerHooks`.
//
// What a Next site does, with next-sanity's own code: `defineLive().sanityFetch`
// reads a post and keeps the cache tags it would hand Next's fetch cache;
// `defineLive().SanityLive` (the server component) computes the props it gives
// its client component; this script then does what that client component does
// (`client.live.events()` from @sanity/client, `sanity:` prefixed tags through
// next-sanity's `parseTags`). Checked, on a post of its own that it removes after:
//
//   1. the token path with drafts: a welcome within 30 s; a draft edit and then
//      a publish (the Actions API, as Studio publishes, with the signed review
//      from publish-review confirmed) each send a message whose
//      tags hit the post page's cache tags and not an unrelated page's; after
//      each, the refetch the `refresh` action triggers shows the new title;
//   2. the anonymous published path, which Barkpark refuses for now (#24138):
//      no welcome. When that changes this check fails on purpose, so the docs
//      and this line are updated together.
//
// Needs the same environment as seed.mjs. Never prints the token.
import { registerHooks } from 'node:module'

// The two things Next's bundler does that plain node does not: `next/*` has no
// exports map (the bundler adds `.js`), and a 'use client' module imported by a
// server component becomes a client reference. The stub stands in for that
// reference; its props are what the browser component would receive.
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === 'next-sanity/live/client-components') {
      return { url: 'data:text/javascript,export function SanityLive(){}', shortCircuit: true }
    }
    if (/^next\/[a-z-]+$/.test(specifier)) return next(`${specifier}.js`, context)
    return next(specifier, context)
  },
})

const { createClient } = await import('next-sanity')
const { defineLive, parseTags } = await import('next-sanity/live')

function need(name) {
  const v = process.env[name]
  if (!v) {
    console.error(`live-check: missing environment variable ${name}`)
    process.exit(2)
  }
  return v
}

const projectId = need('NEXT_PUBLIC_SANITY_PROJECT_ID')
const dataset = need('NEXT_PUBLIC_SANITY_DATASET')
const apiHost = need('NEXT_PUBLIC_SANITY_API_HOST')
const readToken = need('SANITY_API_READ_TOKEN')
const writeToken = need('SANITY_API_WRITE_TOKEN')
const apiVersion = '2025-02-19'

// src/sanity/client.ts: Barkpark answers an unshared dataset 403 without a
// token, so the server client carries one, as the site's does.
const client = createClient({
  projectId,
  dataset,
  apiVersion,
  apiHost,
  useProjectHostname: false,
  token: readToken,
  useCdn: false,
  perspective: 'published',
})
const writer = client.withConfig({ token: writeToken })

const POST_QUERY = `*[_type == "post" && slug.current == $slug][0] { _id, title }`
const OTHER_QUERY = `*[_id == $id][0] { _id, title }`
const slug = `live-check-${Date.now()}`
const publishedId = `post-${slug}`
const draftId = `drafts.${publishedId}`

let failed = 0
const check = (ok, line) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${line}`)
  if (!ok) failed++
}

// strict: perspective and stega are passed, so nothing reads a request's
// cookies or draft mode, which only exist inside a Next request.
const { sanityFetch, SanityLive } = defineLive({
  client,
  serverToken: readToken,
  browserToken: readToken,
  strict: true,
})
const fetchPost = (perspective) =>
  sanityFetch({ query: POST_QUERY, params: { slug }, perspective, stega: false })

// The client component's subscription: SanityLive.js, minus React. Resolves
// each event in order; `next(ms)` waits for the next one.
function subscribe(props) {
  const { config } = props
  const browser = createClient({
    ...config,
    ignoreBrowserTokenWarning: true,
    useCdn: false,
  })
  const queue = []
  let wake = null
  const push = (e) => {
    queue.push(e)
    if (wake) wake()
  }
  const sub = browser.live
    .events({ includeDrafts: props.includeDrafts, tag: props.requestTag, waitFor: props.waitFor })
    .subscribe({ next: push, error: (error) => push({ type: 'error', error }) })
  async function next(ms) {
    const deadline = Date.now() + ms
    while (queue.length === 0) {
      const left = deadline - Date.now()
      if (left <= 0) return null
      await new Promise((r) => {
        wake = r
        setTimeout(r, left)
      })
      wake = null
    }
    return queue.shift()
  }
  // Skips reconnects; returns the first event of a type in `types`, or null.
  async function nextOf(types, ms) {
    const deadline = Date.now() + ms
    for (;;) {
      const e = await next(deadline - Date.now())
      if (!e || types.includes(e.type)) return e
      console.log(`     (live event ${e.type})`)
    }
  }
  return { nextOf, close: () => sub.unsubscribe() }
}

// What SanityLive does with a message: prefix every tag with `sanity:` and
// hand them to its action; a tag action reads them with parseTags. A page is
// invalidated when one of its cache tags is in the list.
function invalidated(event, pages) {
  const { tags } = parseTags(event.tags.map((t) => `sanity:${t}`))
  return Object.keys(pages).filter((page) => pages[page].tags.some((t) => tags.includes(t)))
}

async function cleanup() {
  try {
    await writer.transaction().delete(draftId).delete(publishedId).commit({ visibility: 'sync' })
  } catch (err) {
    console.log(`     cleanup: ${err.message}`)
  }
}

try {
  await writer.createOrReplace(
    {
      _id: draftId,
      _type: 'post',
      title: 'Live check draft',
      slug: { _type: 'slug', current: slug },
    },
    { visibility: 'sync' },
  )
  // Another published post: its page must not be invalidated by this post.
  const other = await client.fetch(
    `*[_type == "post" && !(_id in path("drafts.**")) && _id != $id][0]._id`,
    { id: publishedId },
  )
  check(typeof other === 'string', `another published post to compare with (${other})`)

  // ── 1. the token path with drafts ──────────────────────────────────────────
  const draftPage = await fetchPost('drafts')
  const publishedPage = await fetchPost('published')
  const otherPage = await sanityFetch({
    query: OTHER_QUERY,
    params: { id: other },
    perspective: 'published',
    stega: false,
  })
  check(draftPage.data?.title === 'Live check draft', `sanityFetch (drafts) reads the draft`)
  check(publishedPage.data === null, `sanityFetch (published) does not see the draft`)
  for (const [name, page] of Object.entries({ draftPage, publishedPage, otherPage })) {
    check(
      page.tags.length > 0 && page.tags.every((t) => t.startsWith('sanity:')),
      `${name} carries sanity: cache tags (${page.tags.length})`,
    )
  }

  const props = (await SanityLive({ includeDrafts: true })).props
  check(props.config.token === readToken, 'SanityLive includeDrafts hands the browser token over')
  check(props.action === 'refresh', `SanityLive includeDrafts acts by refresh (${props.action})`)

  const live = subscribe(props)
  try {
    const welcome = await live.nextOf(['welcome', 'error', 'goaway'], 30_000)
    check(welcome?.type === 'welcome', `welcome within 30 s (${welcome?.type ?? 'nothing'})`)

    await writer
      .patch(draftId)
      .set({ title: 'Live check draft, edited' })
      .commit({ visibility: 'sync' })
    const edit = await live.nextOf(['message', 'restart', 'error', 'goaway'], 15_000)
    check(edit?.type === 'message', `a draft edit sends a message (${edit?.type ?? 'nothing'})`)
    if (edit?.type === 'message') {
      const hit = invalidated(edit, { draftPage, otherPage })
      check(hit.includes('draftPage'), `its tags hit the drafts post page`)
      check(!hit.includes('otherPage'), `its tags miss the other post's page`)
      const refreshed = await fetchPost('drafts')
      check(
        refreshed.data?.title === 'Live check draft, edited',
        `the refresh shows the edit (${refreshed.data?.title})`,
      )
    }

    // Publishing promotes the whole draft, so Barkpark asks the publisher to
    // review it first (docs/contracts/publish-approval.md): the signed review
    // goes back on the action with an explicit confirmation.
    const reviewRes = await fetch(`${apiHost}/v1/data/publish-review/${dataset}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${writeToken}`, 'content-type': 'application/json' },
      body: JSON.stringify({ id: publishedId, type: 'post' }),
      signal: AbortSignal.timeout(15_000),
    })
    const review = reviewRes.ok ? (await reviewRes.json()).review : null
    if (!reviewRes.ok) await reviewRes.body?.cancel()
    check(typeof review === 'string', `a publish review is signed (HTTP ${reviewRes.status})`)
    await writer.action(
      {
        actionType: 'sanity.action.document.publish',
        draftId,
        publishedId,
        publishApproval: { review, confirm: true },
      },
      { visibility: 'sync' },
    )
    const pub = await live.nextOf(['message', 'restart', 'error', 'goaway'], 15_000)
    check(pub?.type === 'message', `a publish sends a message (${pub?.type ?? 'nothing'})`)
    if (pub?.type === 'message') {
      const hit = invalidated(pub, { publishedPage, otherPage })
      check(hit.includes('publishedPage'), `its tags hit the published post page`)
      check(!hit.includes('otherPage'), `its tags miss the other post's page`)
      const refreshed = await fetchPost('published')
      check(
        refreshed.data?.title === 'Live check draft, edited',
        `the refresh shows the published post (${refreshed.data?.title})`,
      )
    }
  } finally {
    live.close()
  }

  // ── 2. the anonymous published path (#24138) ───────────────────────────────
  const anon = (await SanityLive({ includeDrafts: false })).props
  check(anon.config.token === undefined, 'SanityLive without drafts sends no token')
  const anonLive = subscribe(anon)
  try {
    const first = await anonLive.nextOf(['welcome', 'error', 'goaway'], 10_000)
    check(
      first?.type === 'error',
      `the anonymous stream ends in an error, no welcome (${first?.type ?? 'nothing'})`,
    )
  } finally {
    anonLive.close()
  }
  // The same request the browser makes, to name why: the gate's status.
  const url = new URL(`${apiHost}/v${apiVersion}/data/live/events/${dataset}`)
  const res = await fetch(url, {
    headers: { accept: 'text/event-stream' },
    signal: AbortSignal.timeout(10_000),
  })
  await res.body?.cancel()
  check(
    res.status === 401 || res.status === 403,
    `the anonymous stream is refused ${res.status}, pending #24138`,
  )
} catch (err) {
  check(false, `unexpected error: ${err.message}`)
} finally {
  await cleanup()
}

if (failed) {
  console.error(`live-check: ${failed} check(s) failed`)
  process.exit(1)
}
console.log('live-check: defineLive refreshes the post page after a draft edit and a publish')
process.exit(0)
