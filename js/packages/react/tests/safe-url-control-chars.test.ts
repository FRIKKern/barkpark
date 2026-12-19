// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// `safeUrl` (src/inline.tsx) is the scheme allow-list every CMS-authored link
// passes through before it is spliced into an `<a href="…">` — the live sinks
// are the `link` MARK and the `link` NODE emitters in this same file.
//
// The rows live once, in the pack's api/priv/portable_doc/spec/safe-url.cases.json:
// href is the stored value, out the URL a renderer writes, or null when it
// refuses (safeUrl writes "#"). Render.Util.safe_url/1, web/lib/safe-href.ts,
// the editor's safeUrl and pdrender's sanitizeURL are held to the same file.
// This file adds only what the pack cannot say: where a browser resolves what
// safeUrl emits, that the live sink emits it, and values JSON cannot carry.
//
// The WHATWG URL parser DELETES every ASCII tab (0x09), LF (0x0A) and CR (0x0D)
// from a URL string BEFORE parsing it. So `/<TAB>/evil.example/phish` is not a
// path segment named "<TAB>" — the browser resolves it as `//evil.example/phish`,
// an off-site navigation from a link the allow-list said was root-relative. The
// resolution checks below assert the RESOLVED URL, not just the returned string:
// resolution is where the harm lands.

import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { renderInlines, safeUrl } from '../src/inline'

const CASES = new URL('../../../../api/priv/portable_doc/spec/safe-url.cases.json', import.meta.url)
type Row = { group: string; href: unknown; out: string | null }
const { cases } = JSON.parse(readFileSync(CASES, 'utf8')) as { cases: Row[] }

/** Where a browser would actually navigate for this href on a reader page. */
const BASE = 'https://demo.barkpark.cloud/d/paper/x'
const resolves = (href: string) => new URL(href, BASE).href

/** `safeUrl` attribute-escapes its output; undo that to get the raw href a
 *  browser would parse out of the emitted markup. */
const unescapeAttr = (s: string) =>
  s
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&gt;/g, '>')
    .replace(/&lt;/g, '<')
    .replace(/&amp;/g, '&')

describe('safeUrl — the pack’s safe-url cases', () => {
  it('is the exported guard, and the file holds kept and refused rows', () => {
    expect(typeof safeUrl).toBe('function')
    // A file that lost its rows, or its kept or refused half, would pass every row and prove nothing.
    expect(cases.some((row) => typeof row.out === 'string')).toBe(true)
    expect(cases.some((row) => row.out === null)).toBe(true)
  })

  for (const group of [...new Set(cases.map((row) => row.group))]) {
    it(group, () => {
      for (const { href, out } of cases.filter((row) => row.group === group)) {
        expect(unescapeAttr(safeUrl(href)), `safeUrl(${JSON.stringify(href)})`).toBe(out ?? '#')
      }
    })
  }
})

describe('safeUrl — what is emitted is what resolves', () => {
  it('no kept row still carries tab/LF/CR, and no root-relative row resolves off-site', () => {
    for (const { href } of cases) {
      const emitted = unescapeAttr(safeUrl(href))
      expect(emitted, `safeUrl(${JSON.stringify(href)})`).not.toMatch(/[\t\n\r]/)
      if (emitted.startsWith('/')) {
        expect(new URL(resolves(emitted)).origin, `safeUrl(${JSON.stringify(href)})`).toBe(
          'https://demo.barkpark.cloud',
        )
      }
    }
  })

  it('the live <a href> sink writes "#" for every refused string row', () => {
    for (const { href, out } of cases) {
      if (typeof href !== 'string' || out !== null) continue
      const html = renderInlines([{ type: 'text', value: 'click', marks: [{ type: 'link', href }] }])
      expect(/href="([^"]*)"/.exec(html)?.[1], `link mark with href ${JSON.stringify(href)}`).toBe('#')
    }
  })
})

describe('safeUrl — values JSON cannot carry', () => {
  it('fails soft to #', () => {
    // @barkpark/react ships CJS/ESM to plain JS callers with no types, so the
    // shape guard is a runtime guarantee, not a type-level one.
    expect(safeUrl(undefined)).toBe('#')
    expect(safeUrl({ toString: () => 'javascript:alert(1)' })).toBe('#')
  })
})
