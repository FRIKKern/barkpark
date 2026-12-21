// The repo's `templates/next-starter` (the Barkpark Cloud node-slot site) keeps
// its own copy of this package's shared webhook route, because it is built and
// shipped as a standalone tree and cannot import from `templates/_shared`.
// The copy must stay byte-identical, so a fix to the signature check or the
// fail-closed 503 here reaches both. Edit `_shared` first, then copy it over.
import { describe, it, expect } from 'vitest'
import { promises as fs } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const ROUTE = path.join('app', 'api', 'barkpark', 'webhook', 'route.ts')
const SHARED = path.resolve(HERE, '..', 'templates', '_shared', ROUTE)
const NEXT_STARTER = path.resolve(HERE, '..', '..', '..', '..', 'templates', 'next-starter', 'src', ROUTE)

describe('next-starter webhook route', () => {
  it('is byte-identical to the shared starter route', async () => {
    const shared = await fs.readFile(SHARED, 'utf8')
    const copy = await fs.readFile(NEXT_STARTER, 'utf8')
    expect(shared).toContain('createWebhookHandler')
    expect(copy).toBe(shared)
  })
})
