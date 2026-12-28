// The website-starter's contact form hands a message that was not sent back to
// the page (template-contact-keeps-words.test.ts). `useActionState` then sends
// its previous answer along with the next try, so the text counted twice: a
// visitor who pasted 1.2 MiB, was asked to shorten it and tried again with
// 1.0 MiB went over the site's 2 MB request limit and got the error page, with
// everything lost. Text the visitor had deleted was sent once more, too.
//
// This renders the REAL page and calls the REAL submitContact of a scaffolded
// site, with the previous answer React really passes. Only the wire is a
// stand-in: `serverReference` puts the bound arguments in hidden fields the way
// Next's client does. React and jsdom come from the nextjs package next door.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { promises as fs } from 'node:fs'
import { createRequire } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import { PassThrough } from 'node:stream'
import { fileURLToPath } from 'node:url'
import { compileFunction } from 'node:vm'
import ts from 'typescript'
import { scaffold } from '../src/scaffold'

type Fields = { name: string; email: string; message: string }
type State = { ok: boolean; message: string; values?: Fields }
type Submit = (prev: State, formData: FormData) => Promise<State>
/** What React hands the renderer after a post without JavaScript. */
type Postback = [state: State, key: string, id: string, boundArgs: number]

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
let ContactPage: unknown
beforeAll(async () => {
  site = await fs.mkdtemp(path.join(os.tmpdir(), 'cba-contact-next-'))
  await scaffold({
    template: 'website-starter',
    targetDir: site,
    projectName: 'contact-next-fixture',
    pmCommand: 'npm',
  })
  const contact = path.join(site, 'app', 'contact')
  submitContact = ((await import(path.join(contact, 'actions.ts'))) as { submitContact: Submit })
    .submitContact

  const { outputText } = ts.transpileModule(
    await fs.readFile(path.join(contact, 'page.tsx'), 'utf8'),
    {
      compilerOptions: {
        jsx: ts.JsxEmit.ReactJSX,
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
      },
    },
  )
  const page: { default?: unknown } = {}
  const pageRequire = (name: string): unknown =>
    name === './actions' ? { submitContact: serverReference() } : load(name)
  compileFunction(outputText, ['require', 'exports'])(pageRequire, page)
  ContactPage = page.default
}, 60_000)
afterAll(async () => {
  if (site) await fs.rm(site, { recursive: true, force: true })
})

let visitor = 0
beforeEach(() => {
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

function renderPage(postback: Postback | null): Promise<string> {
  const { createElement } = load('react') as { createElement: (type: unknown) => unknown }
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
    const { pipe } = renderToPipeableStream(createElement(ContactPage), {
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

/** A browser with JavaScript: the page wakes up on what the server rendered. */
async function withJavaScript(postback: Postback | null = null) {
  const { window, form } = openPage(await renderPage(postback))
  const before = new Map<string, PropertyDescriptor | undefined>()
  const globals = { window, document: window.document, FormData: window.FormData }
  for (const [name, value] of Object.entries({ ...globals, IS_REACT_ACT_ENVIRONMENT: true })) {
    before.set(name, Object.getOwnPropertyDescriptor(globalThis, name))
    Object.defineProperty(globalThis, name, { value, configurable: true, writable: true })
  }
  const { act, createElement } = load('react') as {
    act: (work: () => Promise<void>) => Promise<void>
    createElement: (type: unknown) => unknown
  }
  const { hydrateRoot } = load('react-dom/client') as {
    hydrateRoot: (at: Element, node: unknown, options: object) => { unmount: () => void }
  }
  let root: { unmount: () => void } | undefined
  await act(async () => {
    root = hydrateRoot(window.document.getElementById('root')!, createElement(ContactPage), {
      formState: postback,
    })
  })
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
    async close() {
      await act(async () => root?.unmount())
      for (const [name, was] of before) {
        if (was) Object.defineProperty(globalThis, name, was)
        else Reflect.deleteProperty(globalThis, name)
      }
    },
  }
}

describe.each([
  ['with JavaScript', withJavaScript],
  ['without JavaScript', withoutJavaScript],
] as const)('the contact form %s', (_label, open) => {
  async function visit(run: (page: Awaited<ReturnType<typeof open>>) => Promise<void>) {
    const page = await open()
    try {
      await run(page)
    } finally {
      if ('close' in page) await page.close()
    }
  }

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
      expect(shown(page.form())).toEqual({ name: '', email: '', message: '' })
      expect(server.written).toHaveLength(1)
      expect((server.written[0] as Fields).message).toBe('THIRD')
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

describe('the contact form when JavaScript arrives after a failed try', () => {
  it.each([1, 2])('shows the answer to the next try, after %s without', async (tries) => {
    server.down = true
    const early = await withoutJavaScript()
    for (const fields of [first, second].slice(0, tries)) await early.send(fields)

    const page = await withJavaScript(early.postback())
    try {
      const sent = await page.send(third)
      expect(sent).not.toContain('FIRST')
      expect(sent).not.toContain('SECOND')
      expect(shown(page.form())).toEqual(third)

      server.down = false
      await page.send(third)
      expect(status(page.form())).toContain('Thanks')
      expect(shown(page.form())).toEqual({ name: '', email: '', message: '' })
      expect(server.written).toHaveLength(1)
    } finally {
      await page.close()
    }
  })
})
