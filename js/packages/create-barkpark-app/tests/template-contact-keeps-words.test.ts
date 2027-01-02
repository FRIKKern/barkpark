// The answer of the website-starter's contact form never holds what the visitor
// typed. The page keeps the words in the browser when a message is not sent
// (template-contact-next-try.test.ts renders it). Words in the answer would be
// sent once more with the next try, and a page without JavaScript would have to
// write them into the form.
//
// This drives the REAL submitContact of a scaffolded site; only Next's headers
// and the Barkpark write are stubbed.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { scaffold } from '../src/scaffold'

type State = { ok: boolean; message: string }
type Actions = { submitContact: (prev: State, formData: FormData) => Promise<State> }

const server = { ip: '', down: false, written: [] as unknown[] }

vi.mock('next/headers', () => ({
  headers: async () => new Headers({ 'x-forwarded-for': server.ip }),
}))
vi.mock('@barkpark/core', () => ({ createClient: () => ({ withConfig: () => ({}) }) }))
vi.mock('@barkpark/nextjs/actions', () => ({
  defineActions: () => ({
    createDoc: async (doc: unknown) => {
      if (server.down) throw new Error('ECONNREFUSED')
      server.written.push(doc)
    },
  }),
}))

let site = ''
let submitContact: Actions['submitContact']
beforeAll(async () => {
  site = await fs.mkdtemp(path.join(os.tmpdir(), 'cba-contact-'))
  await scaffold({
    template: 'website-starter',
    targetDir: site,
    projectName: 'contact-fixture',
    pmCommand: 'npm',
  })
  const actions = (await import(path.join(site, 'app', 'contact', 'actions.ts'))) as Actions
  submitContact = actions.submitContact
}, 60_000)
afterAll(async () => {
  if (site) await fs.rm(site, { recursive: true, force: true })
})

let visitor = 0
beforeEach(() => {
  visitor += 1
  server.ip = `203.0.113.${visitor}` // the rate limit counts per address
  server.down = false
  server.written = []
  vi.spyOn(console, 'error').mockImplementation(() => {})
})

const typed = { name: ' Ada', email: 'ada@example.com', message: 'Hello,\n\n  a long story ' }

function send(fields: Record<string, string>): Promise<State> {
  const form = new FormData()
  for (const [name, value] of Object.entries(fields)) form.set(name, value)
  return submitContact({ ok: false, message: '' }, form)
}

/** An error line, and nothing else. */
function expectOnlyAnError(state: State) {
  expect(state.ok).toBe(false)
  expect(state.message.length).toBeGreaterThan(0)
  expect(Object.keys(state).sort()).toEqual(['message', 'ok'])
  expect(state.message).not.toContain('Ada')
  expect(state.message).not.toContain('a long story')
}

describe('the answer to a contact message that was not sent is only the error', () => {
  it('when the server cannot be reached', async () => {
    server.down = true
    expectOnlyAnError(await send(typed))
  })

  it('when the message is too long', async () => {
    const state = await send({ ...typed, message: 'x'.repeat(5001) })
    expectOnlyAnError(state)
    expect(state.message).toContain('5000')
    expect(state.message).not.toContain('xx')
  })

  it.each(['name', 'email', 'message'])('when %s is missing', async (field) => {
    expectOnlyAnError(await send({ ...typed, [field]: '' }))
    expect(server.written).toHaveLength(0)
  })

  it('when too many messages came from the same address', async () => {
    for (let i = 0; i < 5; i++) expect((await send(typed)).ok).toBe(true)
    expectOnlyAnError(await send(typed))
    expect(server.written).toHaveLength(5)
  })
})
