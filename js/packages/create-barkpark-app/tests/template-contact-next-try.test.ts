// A visitor wrote a message in the website-starter's contact form, the send
// failed, and name, email and message were all gone: React empties a form once
// its action RETURNS, also when it returns an error, and puts each field back to
// its `defaultValue`.
//
// With JavaScript the page now keeps the words in the browser. Without it the
// error is shown and the fields are empty, as before. The page has ONE
// `useActionState`, so the answer shown is always the answer to the last try: a
// message that was sent is never shown as failed, and then sent once more. The
// answer goes along with the next try, so it must not hold the words either: a
// long text would count twice against the site's 2 MB request limit.
//
// This renders the REAL page and calls the REAL submitContact of a scaffolded
// site, with the previous answer React really passes. Only the wire is a
// stand-in: `serverReference` puts the bound arguments in hidden fields the way
// Next's client does. React and jsdom come from the nextjs package next door.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import { PassThrough } from 'node:stream'
import { fileURLToPath } from 'node:url'
import { compileFunction } from 'node:vm'
import ts from 'typescript'
import { scaffold } from '../src/scaffold'

type Fields = { name: string; email: string; message: string }
type State = { ok: boolean; message: string }
type Submit = (prev: State, formData: FormData) => Promise<State>
/** What React hands the renderer after a post without JavaScript. */
type Postback = [state: State, key: string, id: string, boundArgs: number]

const server = { ip: '', down: false, written: [] as unknown[] }

vi.mock('next/headers', () => ({
  headers: async () => new Headers({ 'x-forwarded-for': server.ip }),
}))
vi.mock('server-only', () => ({}))
vi.mock('@barkpark/nextjs/revalidate', () => ({ revalidateBarkpark: vi.fn() }))
vi.mock('@barkpark/core', () => ({
  createClient: (config: { projectUrl: string; dataset: string }) => ({
    config,
    withConfig: ({ token }: { token: string }) => ({
      config: { ...config, token },
      create: async (doc: unknown) => {
        if (server.down) throw new Error('ECONNREFUSED')
        server.written.push(doc)
        return { results: [{ id: 'contact-1', operation: 'create' }] }
      },
    }),
  }),
}))

const HERE = path.dirname(fileURLToPath(import.meta.url))
const load = createRequire(path.resolve(HERE, '..', '..', 'nextjs', 'package.json'))

const ACTION_ID = 'submitContact'
const LIMIT = 2 * 1024 * 1024 // `bodySizeLimit: '2mb'` in _shared/next.config.mjs

let site = ''
let submitContact: Submit
/** The previous answer and the form of each call made with JavaScript. */
let calls: { prev: State; form: FormData }[] = []

function serverReference(bound: unknown[] = []): unknown {
  const call = (...args: unknown[]) => {
    const [prev, form] = [...bound, ...args] as [State, FormData]
    calls.push({ prev, form })
    return submitContact(prev, form)
  }
  return Object.assign(call, {
    bind: (_self: unknown, ...more: unknown[]) => serverReference([...bound, ...more]),
    $$FORM_ACTION: (prefix: string) => {
      const data = new FormData()
      data.append(`$ACTION_${prefix}:0`, JSON.stringify(bound))
      return { name: `$ACTION_REF_${prefix}`, method: 'POST', encType: 'multipart/form-data', data }
    },
    $$IS_SIGNATURE_EQUAL: (id: string, args: number) => id === ACTION_ID && args === bound.length,
  })
}

/** The scaffolded page, compiled as is, with the reference in place of the action. */
let ContactPage: () => Promise<unknown>
let pageElement: unknown
const identity = vi.fn<typeof fetch>()

async function compileComponent(file: string, imports: Record<string, unknown>) {
  const { outputText } = ts.transpileModule(await fs.readFile(file, 'utf8'), {
    compilerOptions: {
      jsx: ts.JsxEmit.ReactJSX,
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
    },
  })
  const component: { default?: unknown } = {}
  const resolve = (name: string): unknown => imports[name] ?? load(name)
  compileFunction(outputText, ['require', 'exports'])(resolve, component)
  return component
}

beforeAll(async () => {
  vi.stubEnv('BARKPARK_CONTACT_FORM', undefined)
  vi.stubEnv('BARKPARK_TOKEN', 'fixture-read-token')
  vi.stubEnv('BARKPARK_SERVER_TOKEN', undefined)
  vi.stubEnv('BARKPARK_API_URL', 'https://cms.example.test')
  // Resolve the same workspace SDK entry as the test's revalidation mock.
  site = await fs.mkdtemp(path.join(HERE, '..', '.cba-contact-next-'))
  await scaffold({
    template: 'website-starter',
    targetDir: site,
    projectName: 'contact-next-fixture',
    pmCommand: 'npm',
  })
  const contact = path.join(site, 'app', 'contact')
  // Import server modules as a production site with only a read token.
  // A module-level resolveServerToken() would throw before the page could render.
  const mode = process.env.NODE_ENV
  vi.stubEnv('NODE_ENV', 'production')
  try {
    submitContact = ((await import(path.join(contact, 'actions.ts'))) as { submitContact: Submit })
      .submitContact
  } finally {
    vi.stubEnv('NODE_ENV', mode)
  }

  const form = await compileComponent(path.join(contact, 'contact-form.tsx'), {
    './actions': { submitContact: serverReference() },
  })
  const page = await compileComponent(path.join(contact, 'page.tsx'), {
    './contact-form': form,
    './contact-server': await import(path.join(contact, 'contact-server.ts')),
  })
  ContactPage = page.default as typeof ContactPage
}, 60_000)
afterAll(async () => {
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  if (site) await fs.rm(site, { recursive: true, force: true })
})

let visitor = 0
beforeEach(() => {
  vi.stubEnv('BARKPARK_CONTACT_FORM', '1')
  vi.stubEnv('BARKPARK_SERVER_TOKEN', 'fixture-server-token')
  identity.mockReset().mockImplementation(async () =>
    Response.json({ token: { permissions: ['read', 'write'] } }),
  )
  vi.stubGlobal('fetch', identity)
  visitor += 1
  server.ip = `198.51.100.${visitor}` // the rate limit counts per address
  server.down = false
  server.written = []
  calls = []
  vi.spyOn(console, 'error').mockImplementation(() => {})
})

function openPage(html: string): { window: Window & typeof globalThis; form: HTMLFormElement } {
  const { JSDOM } = load('jsdom') as {
    JSDOM: new (html: string, options: object) => { window: Window & typeof globalThis }
  }
  const { window } = new JSDOM(`<!doctype html><div id="root">${html}</div>`, {
    url: 'https://site.example/contact',
    pretendToBeVisual: true,
  })
  return { window, form: window.document.querySelector('form')! }
}

type React = {
  act: (work: () => Promise<void>) => Promise<void>
  createElement: (type: unknown, props?: object | null, ...children: unknown[]) => unknown
  Fragment: unknown
  useLayoutEffect: (run: () => void, deps: unknown[]) => void
}

/** Calls `run` as soon as React has taken over the page, before its effects. */
function Arrival({ run }: { run?: () => void }) {
  const { useLayoutEffect } = load('react') as React
  useLayoutEffect(() => run?.(), [])
  return null
}
// The same tree on the server and in the browser: React finds the answer by it.
function view(onArrival?: () => void): unknown {
  const { createElement, Fragment } = load('react') as React
  return createElement(
    Fragment,
    null,
    pageElement,
    createElement(Arrival, { run: onArrival }),
  )
}

async function renderPage(postback: Postback | null): Promise<string> {
  pageElement = await ContactPage()
  const { renderToPipeableStream } = load('react-dom/server') as {
    renderToPipeableStream: (
      node: unknown,
      options: object,
    ) => { pipe: (to: NodeJS.WritableStream) => void }
  }
  return new Promise((resolve, reject) => {
    const out = new PassThrough()
    const chunks: Buffer[] = []
    out.on('data', (chunk: Buffer) => chunks.push(chunk))
    out.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
    const { pipe } = renderToPipeableStream(view(), {
      formState: postback,
      onAllReady: () => pipe(out),
      onError: reject,
    })
  })
}

const field = (form: HTMLFormElement, name: string) =>
  form.elements.namedItem(name) as HTMLInputElement | HTMLTextAreaElement
const shown = (form: HTMLFormElement): Fields => ({
  name: field(form, 'name').value,
  email: field(form, 'email').value,
  message: field(form, 'message').value,
})
function write(form: HTMLFormElement, fields: Fields) {
  for (const [name, value] of Object.entries(fields)) field(form, name).value = value
}
const status = (form: HTMLFormElement) => form.querySelector('[role="status"]')!.textContent

/** Everything a form carries, as text: names and values. */
const carried = (form: FormData) => [...form.entries()].flat().map(String).join('\n')
const bytes = (text: string) => new TextEncoder().encode(text).length

// Three tries with different text. The spaces and line breaks are part of it.
const first = { name: ' Ada', email: 'ada@example.com', message: 'FIRST\n\n  a long story ' }
const second = { name: 'Ada L ', email: 'al@example.com', message: ' SECOND "try"\n' }
const third = { name: 'Ada Lovelace', email: 'love@example.com', message: 'THIRD' }

/** A browser with JavaScript off: every try posts the form and gets a new page. */
async function withoutJavaScript() {
  let postback: Postback | null = null
  let form = openPage(await renderPage(null)).form
  return {
    form: () => form,
    postback: () => postback,
    async send(fields: Fields): Promise<string> {
      write(form, fields)
      const body = new (form.ownerDocument.defaultView as Window & typeof globalThis).FormData(form)
      const names = [...body.keys()]
      const bound = names.find((name) => /^\$ACTION_\d+:0$/.test(name))
      expect(bound, 'the hidden field with the previous answer').toBeDefined()
      const [prev] = JSON.parse(String(body.get(bound!))) as [State]
      const state = await submitContact(prev, body)
      postback = [state, String(body.get('$ACTION_KEY')), ACTION_ID, 0]
      form = openPage(await renderPage(postback)).form
      return carried(body)
    },
  }
}

/**
 * A browser with JavaScript: the page wakes up on what the server rendered.
 * `early` is written before that, and sent the moment the page is awake.
 */
async function withJavaScript(postback: Postback | null = null, early?: Fields) {
  const { window, form } = openPage(await renderPage(postback))
  if (early) write(form, early)
  const before = new Map<string, PropertyDescriptor | undefined>()
  const globals = { window, document: window.document, FormData: window.FormData }
  for (const [name, value] of Object.entries({ ...globals, IS_REACT_ACT_ENVIRONMENT: true })) {
    before.set(name, Object.getOwnPropertyDescriptor(globalThis, name))
    Object.defineProperty(globalThis, name, { value, configurable: true, writable: true })
  }
  const { act } = load('react') as React
  type Root = { unmount: () => void; render: (node: unknown) => void }
  const { hydrateRoot } = load('react-dom/client') as {
    hydrateRoot: (at: Element, node: unknown, options: object) => Root
  }
  let root: Root | undefined
  await act(async () => {
    root = hydrateRoot(
      window.document.getElementById('root')!,
      view(early && (() => form.requestSubmit())),
      { formState: postback },
    )
  })
  // Lets the answer to an early try arrive.
  if (early) await act(() => new Promise<void>((done) => setTimeout(done, 20)))
  return {
    form: () => form,
    async send(fields: Fields): Promise<string> {
      write(form, fields)
      const count = calls.length
      await act(async () => form.requestSubmit())
      expect(calls).toHaveLength(count + 1)
      const { prev, form: body } = calls[count]!
      return `${JSON.stringify(prev)}\n${carried(body)}`
    },
    async refresh() {
      pageElement = await ContactPage()
      await act(async () => root?.render(view()))
      expect(window.document.querySelector('form')).toBe(form)
    },
    async close() {
      await act(async () => root?.unmount())
      for (const [name, was] of before) {
        if (was) Object.defineProperty(globalThis, name, was)
        else Reflect.deleteProperty(globalThis, name)
      }
    },
  }
}

const empty: Fields = { name: '', email: '', message: '' }

describe('the contact page before anyone starts typing', () => {
  it('offers a way back instead of a form on a Cloud site with a read token', async () => {
    vi.stubEnv('BARKPARK_CONTACT_FORM', undefined)
    vi.stubEnv('BARKPARK_SERVER_TOKEN', undefined)
    const html = await renderPage(null)
    const { document } = openPage(html).window
    expect(document.querySelector('form')).toBeNull()
    expect(document.querySelector('a[href="/about"]')).toBeTruthy()
    expect(document.body.textContent).toContain('not accepting messages')
    expect(html).not.toMatch(/token|mutate|API|fixture-server-token/i)
    expect(identity).not.toHaveBeenCalled()
  })

  it('does not infer consent from a server token', async () => {
    vi.stubEnv('BARKPARK_CONTACT_FORM', 'false')
    expect(await renderPage(null)).not.toContain('<form')
    expect(identity).not.toHaveBeenCalled()
  })

  it.each([undefined, '', '  '])('stays closed without a server token (%s)', async (token) => {
    vi.stubEnv('BARKPARK_SERVER_TOKEN', token)
    expect(await renderPage(null)).not.toContain('<form')
    expect(identity).not.toHaveBeenCalled()
  })

  it.each([
    { permissions: ['read'] },
    { permissions: ['read', 'propose'] },
    { permissions: ['tasks'] },
    { permissions: ['write-other'] },
    { permissions: [] },
  ])('stays closed with permissions $permissions', async ({ permissions }) => {
    identity.mockResolvedValueOnce(Response.json({ token: { permissions } }))
    expect(await renderPage(null)).not.toContain('<form')
    expect(identity).toHaveBeenCalledOnce()
  })

  it('stays closed on malformed, rejected or unavailable permission checks', async () => {
    identity
      .mockResolvedValueOnce(Response.json({ token: { permissions: 'write' } }))
      .mockResolvedValueOnce(Response.json({ token: { permissions: ['write'] } }, { status: 403 }))
      .mockRejectedValueOnce(new Error('ECONNREFUSED'))
    for (let i = 0; i < 3; i++) expect(await renderPage(null)).not.toContain('<form')
    expect(identity).toHaveBeenCalledTimes(3)
  })

  it.each(['write', 'admin'])('checks %s on the server before showing the form', async (permission) => {
    identity.mockResolvedValueOnce(Response.json({ token: { permissions: [permission] } }))
    const html = await renderPage(null)
    expect(html).toContain('<form')
    expect(html).not.toMatch(/fixture-server-token|mutate API/)
    expect(identity).toHaveBeenCalledWith(
      'https://cms.example.test/v1/tokens/current',
      expect.objectContaining({
        headers: { Authorization: 'Bearer fixture-server-token' },
        cache: 'no-store',
        redirect: 'error',
      }),
    )
  })
})

describe('the contact form with JavaScript', () => {
  async function visit(run: (page: Awaited<ReturnType<typeof withJavaScript>>) => Promise<void>) {
    const page = await withJavaScript()
    try {
      await run(page)
    } finally {
      await page.close()
    }
  }

  it('says the message did not go through and keeps all three fields for a retry', () =>
    visit(async (page) => {
      server.down = true
      await page.send(first)
      expect(status(page.form())).toContain('could not send your message')
      expect(status(page.form())).not.toContain('ECONNREFUSED')
      expect(shown(page.form())).toEqual(first)
      expect(server.written).toHaveLength(0)

      server.down = false
      await page.send(shown(page.form()))
      expect(status(page.form())).toContain('Thanks')
      expect(shown(page.form())).toEqual(empty)
      expect(server.written).toEqual([
        expect.objectContaining({
          name: first.name.trim(),
          email: first.email,
          message: first.message.trim(),
        }),
      ])
    }))

  it('keeps a failed submission when the permission check also goes offline', () =>
    visit(async (page) => {
      server.down = true
      await page.send(first)
      identity.mockRejectedValueOnce(new Error('offline'))
      await page.refresh()
      expect(status(page.form())).toContain('try again')
      expect(shown(page.form())).toEqual(first)
    }))

  it('shows the latest words after each failed try and is empty when sent', () =>
    visit(async (page) => {
      server.down = true
      await page.send(first)
      expect(shown(page.form())).toEqual(first)
      await page.send(second)
      expect(shown(page.form())).toEqual(second)
      expect(status(page.form())).toContain('try again')

      server.down = false
      await page.send(third)
      expect(status(page.form())).toContain('Thanks')
      expect(shown(page.form())).toEqual(empty)
      expect(server.written).toHaveLength(1)
      expect((server.written[0] as Fields).message).toBe('THIRD')
    }))

  it('keeps the words of a failed try after one that was sent', () =>
    visit(async (page) => {
      await page.send(first)
      expect(shown(page.form())).toEqual(empty)
      server.down = true
      await page.send(second)
      expect(shown(page.form())).toEqual(second)
    }))

  it('keeps the other fields when one is blank', () =>
    visit(async (page) => {
      const blank = { ...first, name: '  ' }
      await page.send(blank)
      expect(status(page.form())).toContain('All fields are required.')
      expect(shown(page.form())).toEqual(blank)
    }))

  it('sends only the new text on the next try', () =>
    visit(async (page) => {
      server.down = true
      await page.send(first)
      expect(await page.send(second)).not.toContain('FIRST')
      expect(await page.send(third)).not.toContain('SECOND')
    }))

  it('takes a shorter text after one that was far too long', () =>
    visit(async (page) => {
      const long = { ...first, message: 'x'.repeat(1.2 * 1024 * 1024) }
      expect(bytes(await page.send(long))).toBeLessThan(LIMIT)
      expect(status(page.form())).toContain('5000')
      expect(shown(page.form()).message.length).toBe(long.message.length)

      const shorter = { ...first, message: 'y'.repeat(1024 * 1024) }
      expect(bytes(await page.send(shorter))).toBeLessThan(LIMIT)
      expect(shown(page.form()).message.length).toBe(shorter.message.length)
    }))
})

describe('the contact form without JavaScript', () => {
  it('shows the error with empty fields, and can be sent afterwards', async () => {
    server.down = true
    const page = await withoutJavaScript()
    for (const fields of [first, second]) {
      await page.send(fields)
      expect(status(page.form())).toContain('try again')
      expect(shown(page.form())).toEqual(empty)
    }

    server.down = false
    const sent = await page.send(third)
    expect(sent).not.toContain('FIRST')
    expect(sent).not.toContain('SECOND')
    expect(status(page.form())).toContain('Thanks')
    expect(shown(page.form())).toEqual(empty)
    expect(server.written).toHaveLength(1)
  })
})

describe('the contact form when JavaScript arrives after a failed try', () => {
  it.each([1, 2])('shows the answer to the next try, after %s without', async (tries) => {
    server.down = true
    const before = await withoutJavaScript()
    for (const fields of [first, second].slice(0, tries)) await before.send(fields)

    const page = await withJavaScript(before.postback())
    try {
      expect(status(page.form())).toContain('try again')
      await page.send(third)
      expect(shown(page.form())).toEqual(third)

      server.down = false
      await page.send(third)
      expect(status(page.form())).toContain('Thanks')
      expect(shown(page.form())).toEqual(empty)
      expect(server.written).toHaveLength(1)
    } finally {
      await page.close()
    }
  })

  // The narrow moment where a sent message was shown as failed: the page is
  // awake, but its effects have not run.
  it.each([1, 2])('shows a message sent at once as sent, after %s without', async (tries) => {
    server.down = true
    const before = await withoutJavaScript()
    for (const fields of [first, second].slice(0, tries)) await before.send(fields)

    server.down = false
    const page = await withJavaScript(before.postback(), third)
    try {
      expect(calls).toHaveLength(1)
      expect(server.written).toHaveLength(1)
      expect((server.written[0] as Fields).message).toBe('THIRD')
      expect(status(page.form())).toContain('Thanks')
      expect(shown(page.form())).toEqual(empty)
    } finally {
      await page.close()
    }
  })

  it('keeps words written before it arrived when that try fails', async () => {
    server.down = true
    const before = await withoutJavaScript()
    await before.send(first)

    const page = await withJavaScript(before.postback(), second)
    try {
      expect(calls).toHaveLength(1)
      expect(calls[0]!.form.get('message')).toBe(second.message)
      expect(status(page.form())).toContain('try again')
      expect(shown(page.form())).toEqual(second)
    } finally {
      await page.close()
    }
  })
})
