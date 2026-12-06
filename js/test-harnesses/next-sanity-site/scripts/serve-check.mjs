// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// Checks the served site: every fixture post page answers 200 with the
// fixture's title and body text, the index lists every title (read live from
// Barkpark on the request), a draft-only post is neither listed nor served,
// and a slug that is not in the fixture is a 404.
import fs from 'node:fs'

const base = (process.env.SITE_URL || 'http://127.0.0.1:3000').replace(/\/$/, '')
const fixture = JSON.parse(
  fs.readFileSync(new URL('../fixture/sanity_site_fixture.json', import.meta.url), 'utf8'),
)

const escape = (s) =>
  s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#x27;')

async function get(path) {
  const res = await fetch(`${base}${path}`, { signal: AbortSignal.timeout(30_000) })
  return { status: res.status, html: await res.text() }
}

// Wait for `next start` to answer.
for (let i = 0; ; i++) {
  try {
    await get('/posts/__not-a-post__')
    break
  } catch (err) {
    if (i >= 60) {
      console.error(`serve-check: ${base} did not answer within 60 s: ${err.message}`)
      process.exit(1)
    }
    await new Promise((r) => setTimeout(r, 1000))
  }
}

let failed = 0
const check = (ok, line) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${line}`)
  if (!ok) failed++
}

for (const doc of fixture.documents) {
  const path = `/posts/${doc.slug.current}`
  const { status, html } = await get(path)
  check(status === 200, `${path} answers ${status}`)
  check(html.includes(`<h1>${escape(doc.title)}</h1>`), `${path} shows the title "${doc.title}"`)
  const text = doc.body[0].children[0].text
  check(html.includes(escape(text)), `${path} shows the body text`)
}

const index = await get('/')
check(index.status === 200, `/ answers ${index.status}`)
for (const doc of fixture.documents) {
  check(index.html.includes(escape(doc.title)), `/ lists "${doc.title}"`)
}

for (const draft of fixture.drafts ?? []) {
  check(!index.html.includes(escape(draft.title)), `/ does not list the draft "${draft.title}"`)
  const page = await get(`/posts/${draft.slug.current}`)
  check(
    page.status === 404,
    `/posts/${draft.slug.current} (draft only) answers ${page.status} (want 404)`,
  )
}

const missing = await get('/posts/not-in-the-fixture')
check(missing.status === 404, `/posts/not-in-the-fixture answers ${missing.status} (want 404)`)

if (failed) {
  console.error(`serve-check: ${failed} check(s) failed`)
  process.exit(1)
}
console.log('serve-check: the served site shows the fixture')
