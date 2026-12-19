// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The JS leg of the code-block LANGUAGE-FIELD parity lock (task-6e6b2661d201ccc0).
//
// THREE engines read this contract from ONE fixture file —
// `api/test/support/fixtures/code-block-lang-parity.json`:
//
//   Go      internal/pdrender/code.go            reads `lang` → chroma lexer + header
//           tested by internal/pdrender/code_block_lang_parity_test.go
//   Elixir  api/lib/barkpark/portable_doc/render/compose.ex   code composer (value only)
//           tested by api/test/barkpark/portable_doc/render/code_block_lang_parity_test.exs
//   JS      js/packages/react/src/blocks/core.ts  `code` emitter (value, lang as data-lang)
//           tested HERE
//
// The language field is `lang`. `language` is a RETIRED alias. The Go TUI engine
// reads `lang` to name the chroma lexer. The Elixir `:article` composer and this
// JS `code` emitter read `lang` for ONE thing (Barkdown plan #27): it rides as a
// `data-lang` attribute on the <pre>, for the reader's client highlighter. The
// source is the same either way. This leg proves it: a block carrying `lang`,
// one carrying the retired `language`, and one carrying neither render to
// IDENTICAL html once `data-lang` is taken out, and only the `lang` case carries
// the attribute. So the SDK can never drift to preferring `language`.
//
// (`b.language` IS read for the `code-tabs` block — a different block type — in
// `codeTabEntries`; that is not the standalone `code` block this fixture pins.)
import { describe, expect, it } from 'vitest'
import { readFileSync } from 'node:fs'
import { renderPortableDocument, type Block } from '../src/PortableDoc'

const FIXTURE_URL = new URL(
  '../../../../api/test/support/fixtures/code-block-lang-parity.json',
  import.meta.url,
)

interface Case {
  name: string
  block: Block
  source: string
  lang: string
  lexer_header: string
}

const fixture = JSON.parse(readFileSync(FIXTURE_URL, 'utf8')) as {
  language_field: string
  retired_alias: string
  cases: Case[]
}

describe('code-block language-field contract (shared fixture)', () => {
  it('reads the one fixture all three engines read, spelling the field `lang`', () => {
    expect(fixture.language_field).toBe('lang')
    expect(fixture.retired_alias).toBe('language')
    expect(fixture.cases.length).toBeGreaterThanOrEqual(3)
  })

  for (const [i, c] of fixture.cases.entries()) {
    it(`${i}: ${c.name} — renders the code source`, () => {
      const html = renderPortableDocument([c.block])
      expect(html, `case ${i} (${c.name}): expected content`).not.toBe('')
      expect(
        html,
        `case ${i} (${c.name}): expected source ${JSON.stringify(c.source)} in the html`,
      ).toContain(c.source)
    })
  }

  it('the JS code emitter reads `lang` only as data-lang; `language` and none render identically', () => {
    // Every case shares one `value`, differing only in the language key (`lang`,
    // the retired `language`, or none). Beyond data-lang the output is one html.
    const htmls = fixture.cases.map((c) => renderPortableDocument([c.block]))
    const bare = htmls.map((html) => html.replace(/ data-lang="[^"]*"/g, ''))
    for (const [i, html] of htmls.entries()) {
      const c = fixture.cases[i]
      if (!c) throw new Error(`missing language fixture case ${i}`)
      expect(
        bare[i],
        `case ${i} (${c.name}): differs (beyond data-lang) from the first case; ` +
          'the JS code emitter must branch on NEITHER `lang` nor `language` for its source',
      ).toBe(bare[0])
      const lang = (c.block as Record<string, unknown>).lang
      if (typeof lang === 'string' && lang.trim() !== '') {
        expect(html, `case ${i} (${c.name}): data-lang expected`).toContain(` data-lang="${lang.trim()}"`)
      } else {
        expect(html, `case ${i} (${c.name}): data-lang must not appear`).not.toContain('data-lang')
      }
    }
  })
})
