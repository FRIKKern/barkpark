// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import ts from 'typescript'
import { describe, expect, it } from 'vitest'
import { generateTypes } from '../src/generate'

/**
 * cca-backlog-reserved-system-field-names: three fixture shapes used to emit
 * TypeScript that failed at the CONSUMER's tsc instead of failing codegen —
 * duplicate schema names (two identical `export interface Post` + a duplicate
 * BarkparkTypeMap key), a field named `_type` (declared twice beside the
 * pinned literal), and a field named `_id` (redeclares the inherited `string`
 * incompatibly). All three are server-gated (content/envelope.ex @reserved
 * rejects them on the live API) and reachable only via a hand-authored --from
 * fixture — hence belt-and-suspenders: fail LOUD with a locatable message
 * before writing a byte.
 */

const env = (schemas: object[]) => ({
  _schemaVersion: 1,
  datasetSchemaHash: 'h',
  schemas: schemas as never,
})

describe('generateTypes — reserved names and duplicates', () => {
  it('compiles when document names shadow the generic types used by another schema', async () => {
    const source = await generateTypes(
      env([
        { name: 'array', fields: [] },
        { name: 'record', fields: [] },
        { name: 'partial', fields: [] },
        {
          name: 'book',
          fields: [
            { name: 'tags', type: 'arrayOf', of: { type: 'string' } },
            { name: 'metadata', type: 'object' },
            { name: 'title', type: 'localizedText' },
          ],
        },
      ]),
    )
    expectTypeChecks(source)
  }, 30_000)

  // The TypeScript compiler run alone can pass the default 5 s on a busy runner.
  function expectTypeChecks(source: string) {
    const options = {
      strict: true,
      noEmit: true,
      // Check the generated file, not TypeScript's own lib files: they were a third of this test's time.
      skipDefaultLibCheck: true,
      types: [],
      lib: ['lib.es2022.d.ts'],
      target: ts.ScriptTarget.ES2022,
    }
    const host = ts.createCompilerHost(options)
    const read = host.getSourceFile
    host.getSourceFile = (file, ...args) =>
      file === 'generated.ts'
        ? ts.createSourceFile(file, source, options.target)
        : read(file, ...args)
    const program = ts.createProgram(['generated.ts'], options, host)
    expect(ts.getPreEmitDiagnostics(program).map((d) => d.messageText)).toEqual([])
  }

  it('keeps documents distinct from all eight helpers and existing document names', async () => {
    const schemas = [
      'barkparkSlug',
      'barkparkSlugDocument',
      'barkparkSlugDocument2',
      'BarkparkImage',
      'BarkparkGeopoint',
      'BarkparkReference',
      'BarkparkPortableTextBlock',
      'BarkparkSystemFields',
      'BarkparkTypeMap',
      'BarkparkAnyDocument',
    ].map((name) => ({ name, fields: [{ name: 'slug', type: 'slug', required: true }] }))
    const output = await generateTypes(env(schemas))
    expect(await generateTypes(env([...schemas].reverse()))).toBe(output)
    const usage = `
      const slug: BarkparkSlug = { current: 'hello' }
      declare const doc: BarkparkTypeMap['barkparkSlug']
      const kind: 'barkparkSlug' = doc._type
      const value: string = doc.slug.current
      const first: BarkparkSlugDocument = {} as BarkparkTypeMap['barkparkSlugDocument']
      const second: BarkparkSlugDocument2 = {} as BarkparkTypeMap['barkparkSlugDocument2']
      const image: BarkparkImageDocument = {} as BarkparkTypeMap['BarkparkImage']
      const point: BarkparkGeopointDocument = {} as BarkparkTypeMap['BarkparkGeopoint']
      declare const anyDoc: BarkparkAnyDocument
      const all: BarkparkAnyDocument = {} as BarkparkTypeMap[keyof BarkparkTypeMap]
      if (anyDoc._type === 'barkparkSlug') {
        const narrowed: BarkparkSlugDocument3 = anyDoc
      }
    `
    expectTypeChecks(output + usage)
  }, 30_000)

  const fields = [
    { name: 'my-title', type: 'string' },
    { name: 'author', type: 'string' },
    { name: 'my-title', type: 'number' },
  ]

  it('reports duplicate fields at their original positions before sorting', async () => {
    await expect(generateTypes(env([{ name: 'post', fields }]))).rejects.toThrow(
      'duplicate field "my-title" in "post" at positions #0 and #2',
    )
  })

  it.each(['composite', 'array', 'arrayOf'])('locates duplicate fields inside %s', async (type) => {
    const row = { type: 'composite', fields }
    const section = type === 'composite' ? row : { type, of: type === 'array' ? [row] : row }
    const post = { name: 'post', fields: [{ name: 'sections', ...section }] }
    const path = type === 'composite' ? 'post.sections' : 'post.sections[]'
    await expect(generateTypes(env([post]))).rejects.toThrow(
      `duplicate field "my-title" in "${path}" at positions #0 and #2`,
    )
  })

  it('allows the same name in separate objects and distinct keys with similar spellings', async () => {
    const title = { name: 'my-title', type: 'string' }
    const post = {
      name: 'post',
      fields: [
        title,
        { name: 'my_title', type: 'number' },
        { name: 'detail', type: 'composite', fields: [title] },
      ],
    }
    const output = await generateTypes(env([post]))
    expect(output.match(/"my-title"\?: string/g)).toHaveLength(2)
    expect(output).toContain('my_title?: number')
  })

  it('duplicate schema names name BOTH positions and the colliding interface', async () => {
    await expect(
      generateTypes(env([{ name: 'post', fields: [] }, { name: 'post', fields: [] }])),
    ).rejects.toThrow('schema #0 ("post") and schema #1 ("post") both become interface "Post"')
  })

  it('names that collide only AFTER identifier sanitising are caught too', async () => {
    await expect(
      generateTypes(env([{ name: 'blog-post', fields: [] }, { name: 'blog_post', fields: [] }])),
    ).rejects.toThrow('both become interface "Blog_post"')
  })

  it('a field named _type is refused with the schema and field position', async () => {
    await expect(
      generateTypes(
        env([{ name: 'post', fields: [{ name: '_type', type: 'string', required: true }] }]),
      ),
    ).rejects.toThrow('schema "post" field #0 is named "_type", a server-reserved system key')
  })

  it('a field named _id is refused the same way', async () => {
    await expect(
      generateTypes(
        env([
          {
            name: 'post',
            fields: [
              { name: 'title', type: 'string', required: true },
              { name: '_id', type: 'number', required: true },
            ],
          },
        ]),
      ),
    ).rejects.toThrow('schema "post" field #1 is named "_id", a server-reserved system key')
  })

  it('a legitimate underscore-prefixed field that is NOT reserved still generates', async () => {
    const out = await generateTypes(
      env([{ name: 'post', fields: [{ name: '_meta', type: 'string', required: true }] }]),
    )
    expect(out).toContain('_meta: string')
  })
})
