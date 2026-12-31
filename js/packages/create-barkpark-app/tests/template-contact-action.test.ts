import { describe, it, expect, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import ts from 'typescript'
import { scaffold } from '../src/scaffold'

import {
  SUBMISSION_FAILED_MESSAGE,
  publicSubmissionMessage,
  serverLogDetail,
} from '../templates/website-starter/lib/submission-error'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const SITE = path.resolve(HERE, '..', 'templates', 'website-starter')
const ACTIONS = path.join(SITE, 'app', 'contact', 'actions.ts')

/** Upstream error strings shaped like what the mutate endpoint actually returns. */
const LEAKY_ERRORS: [string, unknown][] = [
  [
    'a 401 naming the host and dataset',
    new Error('POST https://cms.internal.example/v1/data/mutate/production failed: 401 unauthorized'),
  ],
  [
    'a validation error naming schema fields',
    new Error('mutate failed: 422 {"errors":{"receivedAt":["is invalid"],"email":["required"]}}'),
  ],
  [
    'a token rejection',
    new Error('bearer token "bp_live_9f2c..." is expired or revoked'),
  ],
  ['a thrown string', 'ECONNREFUSED 10.0.0.7:4000'],
  ['a thrown object with .message', { message: 'workspace acme / project marketing not found' }],
  ['null', null],
]

describe('publicSubmissionMessage: the visitor never receives upstream text', () => {
  it.each(LEAKY_ERRORS)('%s -> the fixed sentence, nothing from the error', (_label, err) => {
    const shown = publicSubmissionMessage(err)
    expect(shown).toBe(SUBMISSION_FAILED_MESSAGE)

    // Prove the leak is actually absent, not merely "a different string": no
    // token from the upstream text of length >= 4 may appear in what is shown.
    const upstream =
      err instanceof Error
        ? err.message
        : typeof err === 'string'
          ? err
          : err && typeof err === 'object' && 'message' in err
            ? String((err as { message: unknown }).message)
            : ''
    const secrets = upstream.split(/[\s"{}[\],:]+/).filter((t) => t.length >= 4)
    for (const s of secrets) {
      expect(shown.toLowerCase()).not.toContain(s.toLowerCase())
    }
  })

  it('the fixed sentence is a real, actionable sentence (not empty)', () => {
    // Guards the other failure mode: silencing the error by showing nothing.
    expect(SUBMISSION_FAILED_MESSAGE.length).toBeGreaterThan(20)
    expect(SUBMISSION_FAILED_MESSAGE).toMatch(/try again/i)
  })

  it('the LEAKY_ERRORS fixture really does carry leakable detail', () => {
    // Non-vacuity: if these errors were blank, every assertion above would pass
    // trivially. Assert the sensitive substrings ARE present in the inputs.
    const all = LEAKY_ERRORS.map(([, e]) =>
      e instanceof Error ? e.message : typeof e === 'string' ? e : JSON.stringify(e),
    ).join(' | ')
    for (const needle of ['cms.internal.example', 'production', 'receivedAt', 'bp_live_', '10.0.0.7']) {
      expect(all).toContain(needle)
    }
  })
})

describe('serverLogDetail: the operator DOES get the detail', () => {
  it('keeps the upstream message for the server log', () => {
    const err = new Error('mutate failed: 401 unauthorized')
    expect(serverLogDetail(err)).toContain('mutate failed: 401 unauthorized')
  })

  it('stringifies a non-Error throw', () => {
    expect(serverLogDetail('ECONNREFUSED')).toBe('ECONNREFUSED')
  })
})

// Vitest does not enforce the React Server Components boundary. Check the
// runtime imports against the built entries Next sees, including tsup's banners.
async function checkServerImports(file: string) {
  const source = await fs.readFile(file, 'utf8')
  expect(source).toMatch(/^['"]use server['"]/)
  const { outputText } = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
  })
  const sdk = path.resolve(HERE, '../../nextjs')
  const pkg = JSON.parse(await fs.readFile(path.join(sdk, 'package.json'), 'utf8')) as {
    exports: Record<string, { import: { default: string } }>
  }
  const imports = ts.preProcessFile(outputText).importedFiles
  expect(imports.some(({ fileName }) => fileName === 'next/headers')).toBe(true)
  for (const { fileName } of imports) {
    if (!fileName.startsWith('@barkpark/nextjs/')) continue
    const entry = pkg.exports[fileName.replace('@barkpark/nextjs', '.')]!.import.default
    const bundle = await fs.readFile(path.join(sdk, entry), 'utf8')
    expect(bundle.slice(0, 32), `${fileName} (${entry}) is a client module`).not.toMatch(
      /^['"]use client['"]/,
    )
  }
}

vi.mock('server-only', () => ({}))
vi.mock('next/headers', () => ({ headers: async () => new Headers() }))
const revalidateBarkpark = vi.fn()
vi.mock('@barkpark/nextjs/revalidate', () => ({ revalidateBarkpark }))
vi.mock('@barkpark/core', () => {
  const core = new URL('../../core/dist/index.mjs', import.meta.url).href
  return import(/* @vite-ignore */ core)
})

type State = { ok: boolean; message: string }
type Action = { submitContact: (previous: State, form: FormData) => Promise<State> }

describe('the contact Server Action', () => {
  it('sends one authenticated contact and checks the write result', async () => {
    const targetDir = await fs.mkdtemp(path.join(HERE, '..', '.cba-contact-'))
    const send = vi.fn<typeof fetch>()
    vi.stubGlobal('fetch', send)
    vi.stubEnv('BARKPARK_API_URL', 'https://cms.example.test')
    vi.stubEnv('BARKPARK_DATASET', 'inbox')
    vi.stubEnv('BARKPARK_SERVER_TOKEN', 'fixture-write-token')
    vi.stubEnv('BARKPARK_CONTACT_FORM', '1')
    try {
      await scaffold({ template: 'website-starter', targetDir, projectName: 'site', pmCommand: 'npm' })
      const file = path.join(targetDir, 'app/contact/actions.ts')
      await checkServerImports(file)
      const { submitContact } = (await import(/* @vite-ignore */ pathToFileURL(file).href)) as Action
      const config = pathToFileURL(path.join(targetDir, 'barkpark.config.ts')).href
      const { barkparkClient } = await import(/* @vite-ignore */ config)
      expect(barkparkClient.config.token).toBeUndefined()
      const initial = { ok: false, message: '' }
      const thanks = { ok: true, message: 'Thanks — we’ll be in touch.' }
      const form = new FormData()
      form.set('name', ' Ada ')
      form.set('email', 'ada@example.test')
      form.set('message', ' Please call me. ')

      vi.stubEnv('BARKPARK_CONTACT_FORM', undefined)
      expect((await submitContact(initial, form)).ok).toBe(false)
      expect(send).not.toHaveBeenCalled()
      vi.stubEnv('BARKPARK_CONTACT_FORM', '1')

      form.set('bp_hp', 'spam')
      expect(await submitContact(initial, form)).toEqual(thanks)
      expect(send).not.toHaveBeenCalled()
      form.set('bp_hp', '')

      send.mockResolvedValueOnce(
        Response.json({
          transactionId: 'tx1',
          results: [{ id: 'c1', operation: 'create', document: { _id: 'c1', _type: 'contact' } }],
        }),
      )
      expect(await submitContact(initial, form)).toEqual(thanks)
      expect(send).toHaveBeenCalledTimes(1)
      const [url, init] = send.mock.calls[0]!
      expect(url).toBe('https://cms.example.test/v1/data/mutate/inbox')
      expect(init?.method).toBe('POST')
      expect(new Headers(init?.headers).get('authorization')).toBe('Bearer fixture-write-token')
      expect(JSON.parse(String(init?.body))).toEqual({
        mutations: [
          {
            create: {
              _type: 'contact',
              name: 'Ada',
              email: 'ada@example.test',
              message: 'Please call me.',
              receivedAt: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T/),
            },
          },
        ],
      })
      expect(revalidateBarkpark).toHaveBeenCalledWith(
        expect.objectContaining({ dataset: 'inbox', doc_id: 'c1', type: 'contact' }),
      )

      send.mockResolvedValueOnce(Response.json({ transactionId: 'tx2', results: [] }))
      const log = vi.spyOn(console, 'error').mockImplementation(() => {})
      expect(await submitContact(initial, form)).toEqual({
        ok: false,
        message: SUBMISSION_FAILED_MESSAGE,
      })
      expect(log).toHaveBeenCalled()
      expect(revalidateBarkpark).toHaveBeenCalledTimes(1)

      send.mockResolvedValueOnce(Response.json({ transactionId: 'tx3', results: [{ id: 'c3' }] }))
      revalidateBarkpark.mockImplementationOnce(() => { throw new Error('cache unavailable') })
      expect(await submitContact(initial, form)).toEqual(thanks)
      expect(send).toHaveBeenCalledTimes(3)
      expect(revalidateBarkpark).toHaveBeenCalledTimes(2)
    } finally {
      vi.restoreAllMocks()
      vi.unstubAllEnvs()
      vi.unstubAllGlobals()
      await fs.rm(targetDir, { recursive: true, force: true })
    }
  })

  it('does not interpolate the upstream error into what it returns', async () => {
    const src = await fs.readFile(ACTIONS, 'utf8')
    expect(src).toContain('publicSubmissionMessage')
    // The exact shipped defect line.
    expect(src).not.toContain('Submission failed: ${msg}')
    // And the class of it: no `err.message` reaching the returned state.
    expect(/message:\s*`[^`]*\$\{\s*(msg|err|error)\b/.test(src)).toBe(false)
  })

  it('logs the detail server-side instead of dropping it', async () => {
    const src = await fs.readFile(ACTIONS, 'utf8')
    expect(src).toContain('console.error')
    expect(src).toContain('serverLogDetail')
  })
})

describe('the document type the form writes is documented', () => {
  it('schemas/contact.ts exists and is not publicly readable', async () => {
    const src = await fs.readFile(path.join(SITE, 'schemas', 'contact.ts'), 'utf8')
    expect(src).toContain("name: 'contact'")
    // Submissions carry a visitor's email address — they must not be served over
    // the anonymous public read path the rest of the site uses.
    expect(src).toContain("visibility: 'private'")
    expect(src).not.toContain("visibility: 'public'")
  })

  it('the form writes exactly the type the schema declares', async () => {
    const actions = await fs.readFile(ACTIONS, 'utf8')
    expect(actions).toContain("_type: 'contact'")
  })
})
