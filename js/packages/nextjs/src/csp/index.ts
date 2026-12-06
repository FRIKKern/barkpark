// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// Per-request-nonce Content-Security-Policy for a Barkpark consumer app.
//
// ## Why this lives in the SDK
//
// Wave 5 shipped this as a STANDALONE `lib/csp.ts` + `middleware.ts` pair per
// template — a copy-pasteable teaching artifact with zero cross-package
// coupling. Five copies later the policies had measurably DRIFTED:
//
//   | copy                        | img-src                   | connect-src        | nonce source          |
//   |-----------------------------|---------------------------|--------------------|-----------------------|
//   | blog-starter                | 'self' data: blob:        | 'self'             | btoa(randomUUID())    |
//   | website-starter             | 'self' data: blob: https: | 'self'             | 16B getRandomValues   |
//   | web/ (Next 16 `proxy.ts`)   | 'self' data: blob:        | 'self' + WS origin | btoa(randomUUID())    |
//
// Every divergence is a legitimate per-app need (a hosted hero image, a direct
// live-search WebSocket) riding on a hand-forked policy body. This module keeps
// ONE policy body and turns the three variance points into typed options, so a
// consumer widens `img-src` without also inheriting whatever else that fork
// happened to say.
//
// ## The security floor is not configurable
//
// `default-src`, `object-src`, `base-uri`, `frame-ancestors` and `form-action`
// are fixed — enforced at RUNTIME against `EXTENDABLE_DIRECTIVES`, since the
// `additional` TYPE never closed the door (a `Record<string, readonly
// string[]>` assembled from config is assignable to it with no error, and the
// package is consumable from plain JS besides). Naming a floor directive in
// `additional` THROWS. `script-src` accepts additions but REJECTS `'unsafe-inline'` and
// `'unsafe-eval'`: the whole point of the nonce is that an injected inline
// script cannot execute, and a policy that re-admits `'unsafe-inline'` is
// decoration. Conformant browsers also ignore `'unsafe-inline'` alongside a
// nonce — so a caller who passes it gets a policy that is *either* a silent
// no-op or a real hole depending on the browser. Throwing is the honest answer.
//
// ## Every added source is parsed, not string-matched
//
// The forbidden-source check used to be an exact `includes(src.trim())`, and
// the merge joined additions into the header verbatim. Three inputs walked
// through it: `'UNSAFE-EVAL'` (CSP keywords are case-insensitive, so the
// browser honours it), `https://x 'unsafe-eval'` (one array entry, two tokens
// in the header), and `x; object-src *` (a `;` starts a NEW directive, and
// since the browser keeps the FIRST occurrence of a name, an injected
// `object-src *` ahead of the fixed one replaced the floor). Now every
// addition is split on spaces and tabs, and each token must match
// {@link SOURCE} — a scheme-source, a host-source, a known quoted keyword, or
// a hash — or the call throws naming the token. `;`, `,`, quotes out of
// place and newlines can never match. A `'nonce-…'` addition is refused too:
// a nonce from static config is the same on every response, which is
// `'unsafe-inline'` for anyone who reads one page. The per-request `nonce`
// and `reportUri` are checked as well, since both land in the header.
//
// ## Edge-safe
//
// Web Crypto + `next/server` only — no `node:` imports (see
// js/scripts/check-no-node-imports.sh, which gates this directory).

import { NextResponse, type NextRequest } from 'next/server'

/**
 * The directives a consumer may WIDEN. Everything absent from this union is
 * part of the fixed security floor and cannot be reached from options — an
 * invariant {@link EXTENDABLE_DIRECTIVES} enforces at RUNTIME, because the type
 * alone never did (see that constant's note).
 */
export type ExtendableDirective =
  | 'script-src'
  | 'style-src'
  | 'img-src'
  | 'font-src'
  | 'connect-src'
  | 'frame-src'
  | 'media-src'
  | 'worker-src'

/**
 * The runtime twin of {@link ExtendableDirective} — the allow-list
 * `buildCspPolicy` actually consults.
 *
 * The type could not carry this on its own. `additional` is typed
 * `Partial<Record<ExtendableDirective, readonly string[]>>`, and TypeScript's
 * excess-property check only fires on a fresh object literal: a variable of
 * type `Record<string, readonly string[]>` — the realistic shape when a
 * consumer assembles its policy map from config or env — is assignable with no
 * error. The package also ships CJS/ESM consumable from plain JS, where no
 * type exists at all. Before this list, `buildCspPolicy` read
 * `extra[name as ExtendableDirective]` for EVERY base directive, so
 * `object-src`, `frame-ancestors`, `base-uri`, `form-action` and `default-src`
 * — the five the module header calls fixed — were all reachable from options.
 */
const EXTENDABLE_DIRECTIVES: readonly ExtendableDirective[] = [
  'script-src',
  'style-src',
  'img-src',
  'font-src',
  'connect-src',
  'frame-src',
  'media-src',
  'worker-src',
]

function isExtendable(name: string): name is ExtendableDirective {
  return (EXTENDABLE_DIRECTIVES as readonly string[]).includes(name)
}

/**
 * Coerce one `additional` value into a real source array.
 *
 * The same reason the EXTENDABLE_DIRECTIVES runtime check exists, applied one
 * level down: `additional`'s values are TYPED `readonly string[]`, but a bare
 * STRING is iterable, so `{ 'script-src': "'unsafe-inline'" }` walked the value
 * CHARACTER by character. The forbidden-source check below then compared
 * `'`, `u`, `n`, `s`… against the forbidden list and NEVER FIRED, and the merge
 * loop appended those characters as separate sources. The emitted policy was
 * not actually weaker — a single character is not a valid CSP source
 * expression, so browsers drop it — so this was a FAILED CONTROL, not an open
 * hole. It still mattered: the note on EXTENDABLE_DIRECTIVES justifies its own
 * runtime check by saying the package "ships CJS/ESM consumable from plain JS,
 * where no type exists at all", and the throw was defeated in exactly that
 * scenario. Coercing (rather than throwing on a non-array) keeps the intended
 * value and lets the forbidden-source throw judge it on its merits.
 */
function asSources(value: unknown): readonly string[] {
  if (Array.isArray(value)) return value as readonly string[]
  return typeof value === 'string' && value.length > 0 ? [value] : []
}

/**
 * `script-src` sources that make the nonce meaningless: `'unsafe-inline'` and
 * `'unsafe-eval'` in any case, plus `*`, `scheme://*` and bare scheme-sources
 * (`data:`, `https:` — so the `https:` fallback some strict-CSP guides add is
 * refused too), and a wildcard over a single label (`*.com`, `*.app`).
 * CSP3 browsers ignore these under `'strict-dynamic'`, but older ones honour
 * them for `<script src>`. Wildcard SUBDOMAINS of a real domain
 * (`https://*.example.com`) stay allowed.
 */
const FORBIDDEN_SCRIPT_SOURCE =
  /^(?:'unsafe-(?:inline|eval)'|[a-z][a-z\d+.-]*:|([a-z][a-z\d+.-]*:\/\/)?\*(\.[\w-]+\.?)?(:[\d*]+)?(\/.*)?)$/i

/**
 * One CSP source expression (CSP3 §2.3.1), case-insensitive like the browser:
 * a quoted keyword or hash, a scheme-source (`https:`), or a host-source
 * (`wss://*.example.com:443/path`). Every branch is printable ASCII with no
 * whitespace, `;`, `,`, or quote outside the keyword/hash form, so a token that
 * matches cannot end the directive, start another one, or (being non-ASCII)
 * make the browser discard the whole directive.
 */
const SOURCE =
  /^(?:'(?:self|strict-dynamic|unsafe-(?:inline|eval|hashes|allow-redirects)|wasm-unsafe-eval|trusted-types-eval|inline-speculation-rules|report-sample|(?:report-)?sha(?:256|384|512)-[\w+/-]+=*)'|[a-z][a-z\d+.-]*:|([a-z][a-z\d+.-]*:\/\/)?(\*|(\*\.)?[\w-]+(\.[\w-]+)*\.?)(:(\d+|\*))?(\/[!#-&(-+\--:<-~]*)?)$/i

/** Throw naming the value that would otherwise have been written into the header. */
function refuse(value: unknown, where: string): never {
  throw new Error(`buildCspPolicy: refusing to add ${JSON.stringify(value)} to ${where}`)
}

/**
 * Split one directive's additions on spaces and tabs, and throw on the first
 * token that is not a source expression or that defeats the nonce.
 */
function tokens(name: string, value: unknown): string[] {
  return asSources(value).flatMap((src) =>
    `${src}`.split(/[ \t]+/).filter((tok) => {
      if (
        tok &&
        (!SOURCE.test(tok) ||
          (name === 'script-src' && FORBIDDEN_SCRIPT_SOURCE.test(tok)))
      ) {
        refuse(tok, name)
      }
      return tok !== ''
    }),
  )
}

export interface CspOptions {
  /**
   * Extra sources appended to a directive, e.g.
   * `{ 'img-src': ['https:'], 'connect-src': ['wss://api.example.com'] }`.
   *
   * Appended AFTER the built-in sources and de-duplicated, so passing a source
   * the base policy already carries is a no-op rather than a repeated token.
   */
  additional?: Partial<Record<ExtendableDirective, readonly string[]>>
  /**
   * Emit `report-uri`/`report-to` reporting endpoints. Reporting alone never
   * relaxes the policy.
   */
  reportUri?: string
}

/**
 * The base policy, before per-app additions. Nonce-gated scripts only:
 * `'strict-dynamic'` lets Next's own nonced bootstrap load the app's chunks
 * without a host allow-list, and `style-src 'unsafe-inline'` is kept because
 * Tailwind/Next emit inline `style=` attributes a nonce cannot cover (styles
 * cannot execute script, so this does not weaken the XSS backstop).
 */
function baseDirectives(nonce: string): Array<[string, string[]]> {
  return [
    ['default-src', ["'self'"]],
    ['script-src', ["'self'", `'nonce-${nonce}'`, "'strict-dynamic'"]],
    ['style-src', ["'self'", "'unsafe-inline'"]],
    ['img-src', ["'self'", 'data:', 'blob:']],
    ['font-src', ["'self'"]],
    ['connect-src', ["'self'"]],
    ['object-src', ["'none'"]],
    ['base-uri', ["'self'"]],
    ['frame-ancestors', ["'none'"]],
    ['form-action', ["'self'"]],
  ]
}

/**
 * Build the Content-Security-Policy header value for a single request.
 *
 * Pure — no I/O, no globals — so the policy shape is unit-testable in isolation
 * from the edge runtime. {@link createCspMiddleware} mints the nonce and
 * applies the result.
 *
 * @param nonce - the per-request nonce from {@link generateNonce}.
 * @throws if `additional` names a floor directive, if any added token is not
 *   a CSP source expression (or is a nonce), if `additional['script-src']`
 *   carries `'unsafe-inline'` or `'unsafe-eval'` in any case, or if `nonce` or
 *   `reportUri` could break out of their place in the header — see the module
 *   note on why this is a throw, not a warn.
 */
export function buildCspPolicy(nonce: string, options: CspOptions = {}): string {
  // Validate EVERYTHING that reaches the header before any directive is built,
  // so no partial policy escapes. A Map, not an object, so a polluted
  // `Object.prototype['img-src']` cannot stand in for an unvalidated addition.
  const extra = new Map<string, string[]>()
  for (const [name, raw] of Object.entries(options.additional ?? {})) {
    // Throwing (rather than dropping) is the module's posture throughout: a
    // caller who believes they widened `object-src` and silently did not is
    // worse off than one who is told. Messages stay terse: `dist/csp.mjs`
    // sits under a 1.2 kB size-limit cap (js/CLAUDE.md "Bundle budget").
    if (!isExtendable(name)) {
      throw new Error(
        `buildCspPolicy: "${name}" is in the fixed security floor. ` +
          `Extendable: ${EXTENDABLE_DIRECTIVES.join(' ')}`,
      )
    }
    extra.set(name, tokens(name, raw))
  }
  // The nonce must be base64 / base64url (the shape generateNonce mints) and
  // reportUri printable ASCII with no space, `;`, `,` or quote. Both must be
  // real strings: an object's toString runs once for the test and again for
  // the template, and could answer differently the second time.
  if (typeof nonce != 'string' || !/^[\w+/-]+=*$/.test(nonce)) refuse(nonce, 'the nonce')
  const { reportUri } = options
  if (reportUri && (typeof reportUri != 'string' || !/^[!#-&(-+\--:<-~]+$/.test(reportUri))) {
    refuse(reportUri, 'report-uri')
  }

  // A directive a consumer widens but the base policy never named (e.g.
  // `worker-src`) still needs to exist, or the addition silently falls through
  // to `default-src`.
  const base = baseDirectives(nonce)
  for (const [name, adds] of extra) {
    if (adds.length && !base.some(([n]) => n === name)) base.push([name, ["'self'"]])
  }
  const directives = base.map(([name, sources]) => {
    for (const src of extra.get(name) ?? []) {
      if (!sources.includes(src)) sources.push(src)
    }
    return `${name} ${sources.join(' ')}`
  })

  if (reportUri) directives.push(`report-uri ${reportUri}`)

  return directives.join('; ')
}

/**
 * Mint a fresh, unguessable per-request nonce. 16 random bytes (128 bits) is
 * the unguessability floor the CSP spec asks for; base64 makes it a compact
 * CSP-token-safe string. Uses Web Crypto, present in both the Edge and the
 * Node.js Next.js middleware runtimes.
 */
export function generateNonce(): string {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(16))))
}

/**
 * The `config.matcher` a CSP middleware should ship with: every route EXCEPT
 * static assets, the image optimizer, the favicon and API routes — none of
 * which render app HTML that could host an injected inline script.
 *
 * The `missing` clause skips PREFETCH/RSC requests: they reuse the page's
 * already-nonced payload, and stamping a fresh (different) nonce on the
 * prefetch would mismatch the enforced document.
 */
export const cspMatcher = [
  {
    source: '/((?!_next/static|_next/image|favicon.ico|api).*)',
    missing: [
      { type: 'header', key: 'next-router-prefetch' },
      { type: 'header', key: 'purpose', value: 'prefetch' },
    ],
  },
] as const

/**
 * Build the Next middleware (Next 15 `middleware.ts`) / proxy (Next 16
 * `proxy.ts`) request handler. The two file conventions differ only in the
 * exported symbol NAME — the handler body is identical, which is why this
 * factory serves both:
 *
 * ```ts
 * // middleware.ts (Next 15)      |  // proxy.ts (Next 16)
 * import { createCspMiddleware, cspMatcher } from '@barkpark/nextjs/csp'
 * export const middleware = createCspMiddleware()   // export const proxy = …
 * export const config = { matcher: cspMatcher }
 * ```
 *
 * ## The load-bearing two-header pattern (do NOT simplify to one)
 *
 * The nonce is stamped in two places because two consumers read it from
 * different sources:
 *
 *   1. the FORWARDED REQUEST headers — Next's App-Router renderer reads
 *      `content-security-policy` off the incoming request, extracts the nonce
 *      and stamps its OWN inline bootstrap scripts (`__next_f.push`) with it.
 *      Without this the framework scripts carry no nonce, the enforcing
 *      `script-src` blocks them, and hydration dies into a static shell.
 *      `x-nonce` is forwarded too so a root layout can read it via
 *      `next/headers` and nonce its own inline `<script>`;
 *   2. the RESPONSE headers — the copy the BROWSER enforces. It must carry the
 *      SAME nonce as (1) so the browser trusts the scripts Next nonced.
 *
 * Because the nonce arrives on a request header rather than through
 * `headers()` in the layout, routes stay static-eligible: this flips ZERO
 * routes static→dynamic.
 *
 * ## Ejecting
 *
 * This factory is ~20 lines with no Barkpark-specific state. To take it over,
 * inline the body into your own `middleware.ts` and keep calling
 * {@link buildCspPolicy} — or copy that too. Nothing here is load-bearing for
 * the rest of `@barkpark/nextjs`.
 */
export function createCspMiddleware(
  options: CspOptions = {},
): (request: NextRequest) => NextResponse {
  return function cspMiddleware(request: NextRequest): NextResponse {
    const nonce = generateNonce()
    const policy = buildCspPolicy(nonce, options)

    const requestHeaders = new Headers(request.headers)
    requestHeaders.set('x-nonce', nonce)
    requestHeaders.set('content-security-policy', policy)

    const response = NextResponse.next({ request: { headers: requestHeaders } })
    response.headers.set('content-security-policy', policy)

    return response
  }
}
