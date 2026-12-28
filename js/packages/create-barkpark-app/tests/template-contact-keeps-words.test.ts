// A visitor wrote a message in the website-starter's contact form, the send
// failed, and name, email and message were all gone. React empties an
// uncontrolled form once its action RETURNS, also when what it returns is an
// error, and puts each field back to its `defaultValue`. The fields had none.
// So the action must hand back what was typed, and the page must use it.
//
// This drives the REAL submitContact of a scaffolded site; only Next's headers
// and the Barkpark write are stubbed. The page is checked as source here;
// template-contact-next-try.test.ts renders it and tries again.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { scaffold } from '../src/scaffold'

type State = {
  ok: boolean
  message: string
  values?: { name: string; email: string; message: string }
}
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

// The spaces and the line break are part of what was typed.
const typed = { name: ' Ada', email: 'ada@example.com', message: 'Hello,\n\n  a long story ' }

const untouched: State = { ok: false, message: '' }
function send(fields: Record<string, string>, previous = untouched): Promise<State> {
  const form = new FormData()
  for (const [name, value] of Object.entries(fields)) form.set(name, value)
  return submitContact(previous, form)
}

describe('a contact message that was not sent is handed back as typed', () => {
  it('when the server cannot be reached', async () => {
    server.down = true
    const state = await send(typed)
    expect(state.ok).toBe(false)
    expect(state.values).toEqual(typed)
  })

  it('when the message is too long, all of it', async () => {
    const long = { ...typed, message: 'x'.repeat(5001) }
    const state = await send(long)
    expect(state.ok).toBe(false)
    expect(state.message).toContain('5000')
    expect(state.values).toEqual(long)
  })

  it.each(['name', 'email', 'message'])('when %s is missing', async (field) => {
    const blank = { ...typed, [field]: '' }
    const state = await send(blank)
    expect(state.ok).toBe(false)
    expect(state.values).toEqual(blank)
    expect(server.written).toHaveLength(0)
  })

  it('when too many messages came from the same address', async () => {
    for (let i = 0; i < 5; i++) expect((await send(typed)).ok).toBe(true)
    const state = await send(typed)
    expect(state.ok).toBe(false)
    expect(state.values).toEqual(typed)
    expect(server.written).toHaveLength(5)
  })
})

describe('a contact message that was sent leaves an empty form', () => {
  it('hands nothing back, also after two failed tries with other words', async () => {
    server.down = true
    const once = await send(typed)
    const other = { ...typed, message: 'Shorter this time.' }
    const twice = await send(other, once)
    expect(twice.values).toEqual(other)
    server.down = false
    const state = await send({ ...typed, message: 'Third.' }, twice)
    expect(state.ok).toBe(true)
    expect(state.values).toBeUndefined()
    expect(server.written).toHaveLength(1)
  })
})

describe('the contact page', () => {
  it.each(['name', 'email', 'message'])('fills %s from what was handed back', async (field) => {
    const page = await fs.readFile(path.join(site, 'app', 'contact', 'page.tsx'), 'utf8')
    const tag = page.match(new RegExp(`<(?:input|textarea)\\s[^>]*name="${field}"[^>]*>`))?.[0]
    expect(tag, `the ${field} field`).toBeDefined()
    expect(tag).toContain(`defaultValue={state.values?.${field} ?? ''}`)
  })
})
