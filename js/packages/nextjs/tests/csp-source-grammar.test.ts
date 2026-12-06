// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// Every source `buildCspPolicy` writes into the header is parsed, not
// string-matched.
//
// The forbidden-source check was an exact, case-sensitive
// `includes(src.trim())`, and the merge joined additions verbatim. Before this
// suite, all three of these were ACCEPTED (reproduced against the old build):
//
//   'UNSAFE-EVAL'              CSP keywords are case-insensitive; the browser
//                              honours it.
//   https://x 'unsafe-eval'    one array entry, two tokens in the header.
//   x; object-src *            `;` starts a new directive, and the browser keeps
//                              the FIRST occurrence of a name, so this replaced
//                              the fixed `object-src 'none'`.
//
// `reportUri` and the `nonce` argument reached the header the same way.

import { describe, it, expect } from 'vitest'
import { buildCspPolicy } from '../src/csp'

/** Split a policy into directive → sources, keeping only the FIRST of a name (as browsers do). */
function parse(policy: string): Record<string, string[]> {
  const out: Record<string, string[]> = {}
  for (const part of policy.split(';')) {
    const [name, ...sources] = part.trim().split(/\s+/)
    if (name && !(name.toLowerCase() in out)) out[name.toLowerCase()] = sources
  }
  return out
}

const FLOOR = parse(buildCspPolicy('N'))

const add = (name: string, sources: unknown) =>
  buildCspPolicy('N', {
    additional: { [name]: sources } as Record<string, readonly string[]>,
  })

describe('the three reported bypasses are refused', () => {
  it("script-src 'UNSAFE-EVAL' (keywords are case-insensitive)", () => {
    expect(() => add('script-src', ["'UNSAFE-EVAL'"])).toThrow(/UNSAFE-EVAL/)
    expect(() => add('script-src', ["'Unsafe-Inline'"])).toThrow(/Unsafe-Inline/)
  })

  it("script-src \"https://x 'unsafe-eval'\" (two tokens in one entry)", () => {
    expect(() => add('script-src', ["https://x 'unsafe-eval'"])).toThrow(
      /unsafe-eval/,
    )
    expect(() => add('script-src', ["https://x\t'unsafe-inline'"])).toThrow(
      /unsafe-inline/,
    )
  })

  it('"x; object-src *" (directive injection) in every extendable directive', () => {
    for (const name of [
      'script-src',
      'style-src',
      'img-src',
      'font-src',
      'connect-src',
      'frame-src',
      'media-src',
      'worker-src',
    ]) {
      expect(() => add(name, ['x; object-src *']), name).toThrow(
        `refusing to add "x;" to ${name}`,
      )
    }
  })
})

describe('every token must be a CSP source expression', () => {
  for (const bad of [
    'x;',
    ';',
    'https://a,https://b',
    "https://x'",
    '"https://x"',
    "'self",
    "'nonsense'",
    "'none'",
    'https://x\nobject-src *',
    'https://x\r\n',
    'https://x/ y',
    'https:x',
    '*.',
  ]) {
    it(`refuses ${JSON.stringify(bad)} and names the bad token`, () => {
      // The error carries the first offending token, JSON-quoted so a newline
      // or quote in it is visible rather than swallowed.
      const token = bad.split(/[ \t]+/)[0]
      expect(() => add('img-src', [bad])).toThrow(
        `refusing to add ${JSON.stringify(token)} to img-src`,
      )
    })
  }

  it('refuses a static nonce: it would be the same on every response', () => {
    expect(() => add('script-src', ["'nonce-abc'"])).toThrow(/nonce-abc/)
    expect(() => add('style-src', ["'nonce-abc'"])).toThrow(/nonce-abc/)
  })

  it('refuses non-string entries rather than stringifying them into the header', () => {
    expect(() => add('img-src', [{ toString: () => 'x; object-src *' }])).toThrow()
  })

  for (const ok of [
    'https:',
    'data:',
    'wss://api.example.com',
    'https://*.example.com:443/assets/',
    'cdn.example.com',
    'localhost:3000',
    '*',
    "'self'",
    "'SELF'",
    "'strict-dynamic'",
    "'wasm-unsafe-eval'",
    "'sha256-abc+/def='",
    "'sha384-abc_def-'",
  ]) {
    it(`accepts ${ok}`, () => {
      expect(parse(add('img-src', [ok]))['img-src']).toContain(ok)
    })
  }

  it('splits one entry with several sources into separate, valid tokens', () => {
    expect(parse(add('img-src', ['https://a.example  https://b.example']))['img-src']).toEqual([
      "'self'",
      'data:',
      'blob:',
      'https://a.example',
      'https://b.example',
    ])
  })
})

describe('no accepted input changes a floor directive', () => {
  it('a widened policy keeps every floor directive byte-identical', () => {
    const d = parse(
      buildCspPolicy('N', {
        additional: {
          'script-src': ['https://cdn.example.com', "'sha256-abc='"],
          'img-src': ['https:'],
          'worker-src': ['blob:'],
        },
        reportUri: 'https://report.example.com/csp',
      }),
    )
    for (const floor of ['default-src', 'object-src', 'base-uri', 'frame-ancestors', 'form-action']) {
      expect(d[floor], floor).toEqual(FLOOR[floor])
    }
    expect(d['script-src']?.slice(0, 3)).toEqual(FLOOR['script-src'])
  })
})

describe('reportUri and the nonce cannot break out of their place', () => {
  it('refuses a reportUri carrying ; , quotes or whitespace', () => {
    for (const bad of ['/r; frame-src *', '/r,x', "/r'", '/r x', '/r\n']) {
      expect(() => buildCspPolicy('N', { reportUri: bad }), bad).toThrow(/report-uri/)
    }
    expect(buildCspPolicy('N', { reportUri: '/csp-report' })).toMatch(/; report-uri \/csp-report$/)
  })

  it('refuses a nonce that is not base64', () => {
    for (const bad of ["x' 'unsafe-inline", 'x;', 'a b', '']) {
      expect(() => buildCspPolicy(bad), JSON.stringify(bad)).toThrow(/nonce/)
    }
    expect(() => buildCspPolicy('AbC+/9_-==')).not.toThrow()
  })
})
