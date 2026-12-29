// Run from the installed starter with node --test test/homepage.test.mjs.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { once } from 'node:events'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createServer } from 'node:http'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'

test('the built homepage distinguishes a pin from the most recent update', async (t) => {
  const api = createServer((req, res) => {
    const path = new URL(req.url, 'http://localhost').pathname
    res.setHeader('content-type', 'application/json')
    if (path === '/v1/data/doc/production/post/older') {
      res.end(JSON.stringify({ result: { _id: 'older', _type: 'post', title: 'Older post' } }))
    } else if (path === '/v1/data/query/production/post') {
      res.end(JSON.stringify({ documents: [{ _id: 'recent', _type: 'post', title: 'Recent post' }], total: 1 }))
    } else {
      res.statusCode = 404
      res.end(JSON.stringify({ error: { code: 'not_found' } }))
    }
  })
  api.listen(0, '127.0.0.1')
  await once(api, 'listening')
  t.after(() => api.close())
  const out = await mkdtemp('.astro-home-')
  t.after(() => rm(out, { recursive: true, force: true }))

  async function article(docId) {
    const outDir = join(out, docId || 'unpinned')
    await promisify(execFile)('npm', ['run', 'build', '--', '--outDir', outDir], {
      env: {
        PATH: process.env.PATH,
        BARKPARK_API_URL: `http://127.0.0.1:${api.address().port}`,
        BARKPARK_DATASET: 'production',
        BARKPARK_DOC_TYPE: 'post',
        BARKPARK_DOC_ID: docId,
      },
    })
    const html = await readFile(join(outDir, 'index.html'), 'utf8')
    const match = html.match(/<article\b[^>]*>([\s\S]*?)<\/article>/)
    assert.ok(match, 'missing homepage article')
    return match[1].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ')
  }

  const pinned = await article('older')
  assert.match(pinned, /pinned post/i)
  assert.match(pinned, /Older post/)
  const missing = await article('missing')
  assert.match(missing, /Pinned document unavailable/)
  assert.doesNotMatch(missing, /documents yet|no published|publish one/i)
  assert.match(await article(''), /most recently updated post/i)
})
