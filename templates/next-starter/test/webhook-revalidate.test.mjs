// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// End-to-end, headless: the BUILT node-slot server (`.next/standalone/server.js`)
// against a fake Barkpark API on a free local port.
//
//   publish (fake API changes) → signed webhook → revalidateTag → next request
//   shows the new title
//
// plus the signature check (invalid → 401, nothing expires) and the no-secret
// path (webhook 503, reads stay per request). Run `npm run build` first;
// `npm test` does both.

import { test, before, after } from 'node:test'
import assert from 'node:assert/strict'
import { createHmac } from 'node:crypto'
import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { createServer } from 'node:http'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const SERVER = join(ROOT, '.next', 'standalone', 'server.js')
// Synthetic test value, never a real secret.
const SECRET = 'whsec_synthetic_test_only'
const DATASET = 'production'
const TYPE = 'post'

// ── fake Barkpark API ─────────────────────────────────────────────────────────
const api = { title: 'First title', reads: 0 }
const fake = createServer((req, res) => {
  const path = new URL(req.url, 'http://x').pathname
  if (req.method === 'GET' && path === `/v1/data/query/${DATASET}/${TYPE}`) {
    api.reads += 1
    res.writeHead(200, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ documents: [{ _id: 'post-1', _type: TYPE, title: api.title }], total: 1 }))
    return
  }
  if (req.method === 'GET' && path === `/v1/data/doc/${DATASET}/${TYPE}/older`) {
    res.writeHead(200, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ result: { _id: 'older', _type: TYPE, title: 'Older post' } }))
    return
  }
  res.writeHead(404, { 'content-type': 'application/json' })
  res.end(JSON.stringify({ error: { code: 'not_found' } }))
})

// ── helpers ───────────────────────────────────────────────────────────────────
function listenFree(server, from) {
  return new Promise((resolve, reject) => {
    let port = from
    const attempt = () => {
      server.once('error', (err) => {
        if (err.code === 'EADDRINUSE' && port < from + 500) {
          port += 1
          attempt()
        } else reject(err)
      })
      server.listen(port, '127.0.0.1', () => resolve(port))
    }
    attempt()
  })
}

/** A port above 18000 that nothing listens on right now. */
async function freePort(from) {
  const probe = createServer()
  const port = await listenFree(probe, from)
  await new Promise((r) => probe.close(r))
  return port
}

async function startSite({ apiPort, withSecret, docId = '' }) {
  const port = await freePort(18000 + Math.floor(Math.random() * 2000) + 2000)
  const env = {
    PATH: process.env.PATH,
    NODE_ENV: 'production',
    PORT: String(port),
    HOSTNAME: '127.0.0.1',
    BARKPARK_API_URL: `http://127.0.0.1:${apiPort}`,
    BARKPARK_DATASET: DATASET,
    BARKPARK_DOC_TYPE: TYPE,
    BARKPARK_DOC_ID: docId,
    BUILD_ID: 'test-build',
    CONTENT_REV: 'test-rev',
    ...(withSecret ? { BARKPARK_WEBHOOK_SECRET: SECRET } : {}),
  }
  const child = spawn(process.execPath, [SERVER], { env, stdio: ['ignore', 'pipe', 'pipe'] })
  let log = ''
  child.stdout.on('data', (d) => (log += d))
  child.stderr.on('data', (d) => (log += d))
  const base = `http://127.0.0.1:${port}`
  const deadline = Date.now() + 30_000
  for (;;) {
    if (child.exitCode !== null) throw new Error(`site exited early:\n${log}`)
    try {
      const r = await fetch(`${base}/api/barkpark/webhook`)
      await r.arrayBuffer()
      break
    } catch {
      if (Date.now() > deadline) throw new Error(`site did not start:\n${log}`)
      await new Promise((r) => setTimeout(r, 200))
    }
  }
  return { base, child, log: () => log }
}

async function pageTitle(base) {
  const res = await fetch(`${base}/`)
  assert.equal(res.status, 200)
  const html = await res.text()
  const m = html.match(/<meta name="bp-doc-title" content="([^"]*)"/)
  assert.ok(m, 'bp-doc-title marker missing')
  return m[1]
}

function webhook(base, body, secret) {
  const t = Math.floor(Date.now() / 1000)
  const v1 = createHmac('sha256', secret).update(`${t}.${body}`).digest('hex')
  return fetch(`${base}/api/barkpark/webhook`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-barkpark-signature': `t=${t},v1=${v1}` },
    body,
  })
}

/** The shape Barkpark's dispatcher sends (`Webhooks.Dispatcher.build_payload`). */
function publishPayload() {
  return JSON.stringify({
    event: 'publish',
    type: TYPE,
    doc_id: 'post-1',
    document: { _id: 'post-1', _type: TYPE, title: api.title },
    dataset: DATASET,
    workspace: 'ws',
    project: 'proj',
    sync_tags: [
      `bp:ws:ws:p:proj:ds:${DATASET}:doc:post-1`,
      `bp:ws:ws:p:proj:ds:${DATASET}:type:${TYPE}`,
      `bp:ds:${DATASET}:doc:post-1`,
      `bp:ds:${DATASET}:type:${TYPE}`,
    ],
    timestamp: new Date().toISOString(),
  })
}

// ── tests ─────────────────────────────────────────────────────────────────────
let apiPort
const sites = []

before(async () => {
  assert.ok(existsSync(SERVER), `no build at ${SERVER}: run \`npm run build\` first`)
  apiPort = await listenFree(fake, 18000 + Math.floor(Math.random() * 2000))
})

after(async () => {
  for (const s of sites) s.child.kill('SIGTERM')
  await new Promise((r) => fake.close(r))
})

test('with a secret: cached read, invalid signature 401, valid webhook shows the publish', async () => {
  api.title = 'First title'
  api.reads = 0
  const site = await startSite({ apiPort, withSecret: true })
  sites.push(site)

  assert.equal(await pageTitle(site.base), 'First title')
  assert.equal(await pageTitle(site.base), 'First title')
  assert.equal(api.reads, 1, 'the second view should come from the cache')

  // Publish in Barkpark: the API now answers the new title.
  api.title = 'Second title'
  assert.equal(await pageTitle(site.base), 'First title', 'cached until the webhook')

  const bad = await webhook(site.base, publishPayload(), 'whsec_wrong_value')
  assert.equal(bad.status, 401)
  assert.deepEqual(await bad.json(), { error: 'bad_signature' })
  assert.equal(await pageTitle(site.base), 'First title', 'a bad signature expires nothing')

  // A signed delivery for ANOTHER dataset is accepted but expires nothing:
  // it is the tag match, not any valid POST, that refreshes the page.
  const other = JSON.parse(publishPayload())
  other.dataset = 'staging'
  other.sync_tags = other.sync_tags.map((t) => t.replace(`ds:${DATASET}:`, 'ds:staging:'))
  const elsewhere = await webhook(site.base, JSON.stringify(other), SECRET)
  assert.equal(elsewhere.status, 200, site.log())
  assert.equal(await pageTitle(site.base), 'First title', 'another dataset expires nothing')

  const good = await webhook(site.base, publishPayload(), SECRET)
  assert.equal(good.status, 200, site.log())
  assert.deepEqual(await good.json(), { ok: true })

  assert.equal(await pageTitle(site.base), 'Second title', 'the next request shows the publish')
})

test('without a secret: webhook 503, every view reads the API', async () => {
  api.title = 'First title'
  api.reads = 0
  const site = await startSite({ apiPort, withSecret: false })
  sites.push(site)

  const res = await webhook(site.base, publishPayload(), SECRET)
  assert.equal(res.status, 503)
  assert.deepEqual(await res.json(), { error: 'webhook_not_configured' })

  assert.equal(await pageTitle(site.base), 'First title')
  api.title = 'Second title'
  assert.equal(await pageTitle(site.base), 'Second title')
  assert.equal(api.reads, 2)

  api.title = '   '
  assert.equal(await pageTitle(site.base), 'post-1')
})

test('the homepage distinguishes a pin from the most recent update', async () => {
  async function article(docId) {
    const site = await startSite({ apiPort, withSecret: false, docId })
    sites.push(site)
    const res = await fetch(site.base)
    assert.equal(res.status, 200, site.log())
    const html = await res.text()
    const match = html.match(/<article\b[^>]*>([\s\S]*?)<\/article>/)
    assert.ok(match, 'missing homepage article')
    return match[1].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ')
  }

  const pinned = await article('older')
  assert.match(pinned, /pinned post/i)
  assert.match(pinned, /Older post/)
  const missing = await article('missing')
  assert.match(missing, /Pinned document unavailable/)
  assert.doesNotMatch(missing, /documents yet|no readable|publish one/i)
  assert.match(await article(''), /most recently updated post/i)
})
