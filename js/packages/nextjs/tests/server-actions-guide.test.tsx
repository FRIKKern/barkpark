// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { readFileSync } from 'node:fs'
import { compileFunction } from 'node:vm'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import * as React from 'react'
import * as jsx from 'react/jsx-runtime'
import ts from 'typescript'
import { afterEach, expect, it, vi } from 'vitest'
import * as core from '@barkpark/core'
import * as actions from '../src/actions/index'

vi.mock('next/cache', () => ({ revalidateTag: vi.fn() }))
afterEach(cleanup)

const guide = readFileSync('../../../docs/framework-guides/nextjs/server-actions.mdx', 'utf8')
const example = guide.match(/```tsx twoslash\n([\s\S]*?)```/)![1]!
const files = example.split('// @filename: ').slice(1)

// Compile the two guide files separately so each must import what it uses.
function load(filename: string, imports: Record<string, unknown>) {
  const file = files.find((part) => part.startsWith(filename + '\n'))!
  const { outputText } = ts.transpileModule(file.slice(filename.length), {
    fileName: filename,
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
      jsx: ts.JsxEmit.ReactJSX,
    },
  })
  const exports: Record<string, unknown> = {}
  compileFunction(outputText, ['exports', 'require'])(exports, (name: string) => {
    if (!(name in imports)) throw new Error(`Unexpected guide import: ${name}`)
    return imports[name]
  })
  return exports
}

const post = { _id: 'p7', _type: 'post', _rev: 'r1', title: 'Old' }
type Save = (doc: typeof post) => Promise<typeof post | null>

function loadServer(client: Record<string, unknown>) {
  const revalidateBarkpark = vi.fn()
  const server = load('app/actions/posts.ts', {
    '@barkpark/core': {
      createClient: () => ({ config: { dataset: 'demo' }, ...client }),
      isBarkparkError: core.isBarkparkError,
    },
    '@barkpark/nextjs/revalidate': { revalidateBarkpark },
  })
  return { server, revalidateBarkpark }
}

it('creates a post from the form and revalidates the first result', async () => {
  const draft = { ...post, _id: 'drafts.p7', title: 'New' }
  const create = vi.fn().mockResolvedValue({ results: [{ document: draft }] })
  const { server, revalidateBarkpark } = loadServer({ create })
  const createPost = server.createPost as (form: FormData) => Promise<void>
  const form = new FormData()
  await expect(createPost(form)).rejects.toThrow()
  form.set('title', 'New')
  await createPost(form)
  expect(create).toHaveBeenCalledOnce()
  expect(create).toHaveBeenCalledWith({ _type: 'post', title: 'New' })
  expect(revalidateBarkpark).toHaveBeenCalledWith({ dataset: 'demo', document: draft })
})

it('patches the requested id and type and returns the saved document', async () => {
  const saved = { ...post, title: 'Saved words' }
  const commit = vi.fn().mockResolvedValue({ id: post._id, document: saved })
  const set = vi.fn(() => ({ commit }))
  const patch = vi.fn(() => ({ set }))
  const { server, revalidateBarkpark } = loadServer({ patch })
  const save = server.patchPostTitle as Save
  expect(await save({ ...post, title: 'New words' })).toEqual(saved)
  expect(patch).toHaveBeenCalledWith('p7', 'post')
  expect(set).toHaveBeenCalledWith({ title: 'New words' })
  expect(commit).toHaveBeenCalledWith({ ifMatch: post._rev })
  expect(revalidateBarkpark).toHaveBeenCalledWith({ dataset: 'demo', document: saved })
  await expect(save({ ...post, title: '' })).rejects.toThrow()
  expect(commit).toHaveBeenCalledOnce()
})

function edit(patchPostTitle: Save, BarkparkConflictError = core.BarkparkConflictError) {
  const client = load('app/components/PostEditor.tsx', {
    react: React,
    'react/jsx-runtime': jsx,
    '@barkpark/core': { ...core, BarkparkConflictError },
    '@barkpark/nextjs/actions': actions,
    '@/app/actions/posts': { patchPostTitle },
  })
  const PostEditor = client.PostEditor as React.ComponentType<{ post: typeof post }>
  render(<PostEditor post={post} />)
  return (title: string) => {
    fireEvent.change(screen.getByRole('textbox'), { target: { value: title } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
  }
}

it('sends the typed title and shows it until the server answers', async () => {
  let finish!: (doc: typeof post) => void
  const save = vi.fn(
    () =>
      new Promise<typeof post>((resolve) => {
        finish = resolve
      }),
  )
  edit(save)('New words')
  try {
    expect(save).toHaveBeenCalledWith({ ...post, title: 'New words' })
    expect(screen.getByDisplayValue('New words')).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Save' })).toHaveProperty('disabled', true)
  } finally {
    finish({ ...post, title: 'Saved words' })
  }
  await screen.findByDisplayValue('Saved words')
})

it('restores the last saved title and explains a failed save', async () => {
  const save = vi
    .fn<Save>()
    .mockResolvedValueOnce({ ...post, title: 'Saved' })
    .mockRejectedValueOnce(new Error('offline'))
  const submit = edit(save)
  submit('First edit')
  await waitFor(() =>
    expect(screen.getByRole('button', { name: 'Save' })).toHaveProperty('disabled', false),
  )
  submit('Second edit')
  expect((await screen.findByRole('alert')).textContent).toMatch(/could not save/i)
  await waitFor(() => expect(screen.getByRole('textbox')).toHaveProperty('value', 'Saved'))
})

async function submitRejectedEdit(
  status: number,
  serverCode: string,
  ConflictError = core.BarkparkConflictError,
) {
  const error = new ConflictError('Save rejected', { status, serverCode })
  const commit = vi.fn().mockRejectedValue(error)
  const patch = () => ({ set: () => ({ commit }) })
  const { server, revalidateBarkpark } = loadServer({ patch })
  edit(server.patchPostTitle as Save, ConflictError)('New words')
  const alert = await screen.findByRole('alert')
  expect(commit).toHaveBeenCalledOnce()
  await waitFor(() => expect(screen.getByRole('textbox')).toHaveProperty('value', 'Old'))
  expect(revalidateBarkpark).not.toHaveBeenCalled()
  return alert.textContent
}

it.each([
  { status: 412, serverCode: 'precondition_failed' },
  { status: 409, serverCode: 'rev_mismatch' },
])('shows a dismissible revision conflict for $status $serverCode', async ({ status, serverCode }) => {
  expect(await submitRejectedEdit(status, serverCode)).toMatch(/someone else saved first/i)
  fireEvent.click(screen.getByRole('button', { name: 'Dismiss' }))
  expect(screen.queryByRole('alert')).toBeNull()
})

it.each([
  { status: 409, serverCode: 'halted' },
  { status: 409, serverCode: 'precondition_failed' },
  { status: 412, serverCode: 'rev_mismatch' },
])('shows the ordinary save error for $status $serverCode', async ({ status, serverCode }) => {
  expect(await submitRejectedEdit(status, serverCode)).toMatch(/could not save/i)
  expect(screen.queryByText(/someone else saved first/i)).toBeNull()
})

it('shows a revision conflict when both bundles shorten the error class name', async () => {
  // The SDK uses new.target.name as the default error code.
  class e extends core.BarkparkConflictError {}
  const message = await submitRejectedEdit(412, 'precondition_failed', e)
  expect(message).toMatch(/someone else saved first/i)
})

it('does not submit an empty title', () => {
  const save = vi.fn<Save>().mockResolvedValue(post)
  edit(save)('')
  expect(save).not.toHaveBeenCalled()
})
