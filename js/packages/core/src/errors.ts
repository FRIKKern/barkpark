// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import type { BarkifactConflictError } from './barkifacts'

// Error taxonomy. Every class carries a `code` literal equal to its
// class name so consumers can match across bundle boundaries (pnpm hoist may
// produce duplicate copies; `instanceof` is unreliable, `err.code === '...'`
// is the supported fallback).

/**
 * @internal Constructor input, not catch-site output. Only this package ever
 * builds a Barkpark error; a consumer receives one. Every field declared here
 * is re-surfaced as a readonly property on the thrown instance (`err.requestId`,
 * `err.serverCode`, `err.hint`, `err.details`, `err.reason`) and
 * `BarkparkError` itself is exported — so catch-site code reads the values off
 * the error and never needs to name this type. Publishing it would advertise a
 * shape that is only meaningful to a thrower.
 */
export interface BarkparkErrorOptions {
  cause?: unknown
  requestId?: string
  url?: string
  status?: number
  code?: string
  /** The server envelope's machine-readable `code` (e.g. `mfa_required`,
   *  `rev_mismatch`, `validation_failed`) — distinct from {@link BarkparkError.code},
   *  which is the error's class name. */
  serverCode?: string
  /** Server-supplied, human-readable fix suggestion for this error code (the
   *  envelope's optional `hint` field; same string the `bp` CLI prints). */
  hint?: string
  /** The server envelope's optional structured `details` map (e.g.
   *  `duplicate_task`'s `similar`/`advise`, `schema_has_documents`'s `count`,
   *  `workspace_suspended`'s `reason`) — shape is code-specific; the server
   *  (api/lib/barkpark/content/errors.ex) owns what each code puts here. */
  details?: Record<string, unknown>
  /** The envelope's optional top-level `reason` discriminator — a stable
   *  sub-code the server attaches alongside `code` when one machine `code`
   *  covers more than one cause (e.g. `forbidden`'s `not_a_member` vs. the
   *  generic permission-tier refusal, `unauthorized`'s `replay`). Distinct
   *  from `serverCode`: `code` says WHAT failed, `reason` says WHY. */
  reason?: string
}

/**
 * Abstract base for every Barkpark error. Every subclass sets `code` to its class name,
 * so callers can match across bundle boundaries via `err.code === 'BarkparkAuthError'`
 * when `instanceof` is unreliable (pnpm hoist duplicates).
 */
export abstract class BarkparkError extends Error {
  public readonly code: string
  /** The server's machine-readable error code (e.g. `mfa_required`,
   *  `rev_mismatch`) — distinct from `code` (the class name). Undefined when the
   *  server provided no code (network/timeout errors, client-side guards). */
  public readonly serverCode?: string
  public readonly requestId?: string
  public readonly url?: string
  public readonly status?: number
  public readonly hint?: string
  /** The server envelope's structured `details` map, when present — see
   *  {@link BarkparkErrorOptions.details}. Inherited by every subclass so a
   *  caller never has to guess which error classes carry it. */
  public readonly details?: Record<string, unknown>
  /** The envelope's top-level `reason` discriminator, when present — see
   *  {@link BarkparkErrorOptions.reason}. */
  public readonly reason?: string

  constructor(message: string, opts?: BarkparkErrorOptions) {
    super(message, opts?.cause !== undefined ? { cause: opts.cause } : undefined)
    this.name = new.target.name
    this.code = opts?.code ?? new.target.name
    if (opts?.serverCode !== undefined) this.serverCode = opts.serverCode
    if (opts?.requestId !== undefined) this.requestId = opts.requestId
    if (opts?.url !== undefined) this.url = opts.url
    if (opts?.status !== undefined) this.status = opts.status
    if (opts?.hint !== undefined) this.hint = opts.hint
    if (opts?.details !== undefined) this.details = opts.details
    if (opts?.reason !== undefined) this.reason = opts.reason
  }
}

/**
 * @internal Constructor input for {@link BarkparkAPIError}; see
 * {@link BarkparkErrorOptions} for the reasoning that covers this whole family.
 * The one field it adds is readable at the catch site as `err.body` on the
 * exported error class, so a consumer never needs the options type to get at
 * the raw response body.
 */
export interface BarkparkAPIErrorOptions extends BarkparkErrorOptions {
  body?: unknown
}

/** Generic HTTP-API error (non-2xx with unknown/unclassified error code). Carries the raw body. */
export class BarkparkAPIError extends BarkparkError {
  public readonly body?: unknown
  constructor(message: string, opts?: BarkparkAPIErrorOptions) {
    super(message, opts)
    if (opts?.body !== undefined) this.body = opts.body
  }
}

/** 401/403 or token invalid. Retrying won't help — caller must fix credentials. */
export class BarkparkAuthError extends BarkparkError {}

/** fetch() threw (DNS failure, offline, TLS). Retried only for idempotent writes. */
export class BarkparkNetworkError extends BarkparkError {}

/**
 * @internal Constructor input for {@link BarkparkTimeoutError}; see
 * {@link BarkparkErrorOptions}. Its one field is readable at the catch site as
 * `err.timeoutMs` on the exported error class — which is the supported way to
 * learn which deadline elapsed.
 */
export interface BarkparkTimeoutErrorOptions extends BarkparkErrorOptions {
  timeoutMs?: number
}

/** Per-attempt timeout elapsed (see config.timeoutMs). Carries the timeout value. */
export class BarkparkTimeoutError extends BarkparkError {
  public readonly timeoutMs?: number
  constructor(message: string, opts?: BarkparkTimeoutErrorOptions) {
    super(message, opts)
    if (opts?.timeoutMs !== undefined) this.timeoutMs = opts.timeoutMs
  }
}

/**
 * @internal Constructor input for {@link BarkparkRateLimitError}; see
 * {@link BarkparkErrorOptions}. A consumer backing off on a 429 reads
 * `err.retryAfterMs` off the exported error class; note that the retry engine
 * already caps the server's hint at its own ceiling before sleeping on it.
 */
export interface BarkparkRateLimitErrorOptions extends BarkparkAPIErrorOptions {
  retryAfterMs?: number
}

/** 429 response; exposes `retryAfterMs` from Retry-After header or body details. */
export class BarkparkRateLimitError extends BarkparkAPIError {
  public readonly retryAfterMs?: number
  constructor(message: string, opts?: BarkparkRateLimitErrorOptions) {
    super(message, opts)
    if (opts?.retryAfterMs !== undefined) this.retryAfterMs = opts.retryAfterMs
  }
}

/** 404 (document/schema/dataset missing). `client.doc(...)` swallows this to return `null`. */
export class BarkparkNotFoundError extends BarkparkAPIError {}

/**
 * @internal Constructor input for {@link BarkparkValidationError}; see
 * {@link BarkparkErrorOptions}. Catch-site code reads `err.issues` (Phoenix's
 * `{field, message}` list) and `err.field` off the exported error class, which
 * is what a form-error mapper actually wants.
 */
export interface BarkparkValidationErrorOptions extends BarkparkErrorOptions {
  issues?: unknown[]
  field?: string
  reason?: string
}

/**
 * 422 validation failure (from Phoenix changesets) OR client-side input guard
 * (e.g. patch.set on a system field). `issues` is Phoenix's `{field, message}` list.
 */
export class BarkparkValidationError extends BarkparkError {
  public readonly issues?: unknown[]
  public readonly field?: string
  // `reason` is now declared on the BarkparkError base (wbt-jwt-sdk-error-
  // details-reason) — same type, same undefined-guard — so it is inherited
  // rather than redeclared here; redeclaring it would need an `override`
  // modifier for no behavioral gain.
  constructor(message: string, opts?: BarkparkValidationErrorOptions) {
    super(message, opts)
    if (opts?.issues !== undefined) this.issues = opts.issues
    if (opts?.field !== undefined) this.field = opts.field
    // `reason` is assigned by the BarkparkError base constructor above.
  }
}

/** HMAC signature verification failed (webhook-side). Never thrown on normal client calls. */
export class BarkparkHmacError extends BarkparkError {}

/**
 * @internal Constructor input for {@link BarkparkSchemaMismatchError}; see
 * {@link BarkparkErrorOptions}. All five drift fields are readable at the catch
 * site off the exported error class — which is where a consumer decides whether
 * to re-run codegen or bump `apiVersion`.
 */
export interface BarkparkSchemaMismatchErrorOptions extends BarkparkErrorOptions {
  clientApiVersion?: string
  serverMinApiVersion?: string
  serverMaxApiVersion?: string
  localSchemaHash?: string
  remoteSchemaHash?: string
}

/**
 * apiVersion or schema-hash drift between client and server. Caller should
 * re-run codegen or bump `apiVersion`. See ADR-007 / ADR-011.
 */
export class BarkparkSchemaMismatchError extends BarkparkError {
  public readonly clientApiVersion?: string
  public readonly serverMinApiVersion?: string
  public readonly serverMaxApiVersion?: string
  public readonly localSchemaHash?: string
  public readonly remoteSchemaHash?: string
  constructor(message: string, opts?: BarkparkSchemaMismatchErrorOptions) {
    super(message, opts)
    if (opts?.clientApiVersion !== undefined) this.clientApiVersion = opts.clientApiVersion
    if (opts?.serverMinApiVersion !== undefined) this.serverMinApiVersion = opts.serverMinApiVersion
    if (opts?.serverMaxApiVersion !== undefined) this.serverMaxApiVersion = opts.serverMaxApiVersion
    if (opts?.localSchemaHash !== undefined) this.localSchemaHash = opts.localSchemaHash
    if (opts?.remoteSchemaHash !== undefined) this.remoteSchemaHash = opts.remoteSchemaHash
  }
}

/** Operation not available in this edge runtime (e.g. `listen()` in Workerd). Thrown synchronously. */
export class BarkparkEdgeRuntimeError extends BarkparkError {}

/**
 * @internal Constructor input for {@link BarkparkConflictError}; see
 * {@link BarkparkErrorOptions}. A consumer writing a conflict-recovery flow
 * reads `err.serverEtag` and `err.serverDoc` off the exported error class —
 * that instance IS the recovery surface, and this bag never reaches them.
 */
export interface BarkparkConflictErrorOptions extends BarkparkAPIErrorOptions {
  serverEtag?: string
  serverDoc?: unknown
}

/**
 * 409 conflict (id collision) or 412 precondition failed (ifMatch mismatch).
 * Carries `serverEtag` / `serverDoc` when available for recovery flows.
 * `serverEtag` is read off the 412 ERROR ENVELOPE (`details.expected`) — never
 * off the `ETag` response header, which is a cache validator and would 412 if
 * replayed as `ifMatch`.
 */
export class BarkparkConflictError extends BarkparkAPIError {
  public readonly serverEtag?: string
  public readonly serverDoc?: unknown
  constructor(message: string, opts?: BarkparkConflictErrorOptions) {
    super(message, opts)
    if (opts?.serverEtag !== undefined) this.serverEtag = opts.serverEtag
    if (opts?.serverDoc !== undefined) this.serverDoc = opts.serverDoc
  }
}

/**
 * Union of every concrete error class name — the known values for the `code`
 * argument of {@link isBarkparkError}. Surfaces autocomplete at call sites;
 * the guard still accepts an arbitrary `string` (see the catch-all overload)
 * so codes from a hoisted/older bundle keep working, but only a union member
 * narrows `e` to its subclass.
 */
export type BarkparkErrorCode =
  | 'BarkparkAPIError'
  | 'BarkparkAuthError'
  | 'BarkparkNetworkError'
  | 'BarkparkTimeoutError'
  | 'BarkparkRateLimitError'
  | 'BarkparkNotFoundError'
  | 'BarkparkValidationError'
  | 'BarkparkHmacError'
  | 'BarkparkSchemaMismatchError'
  | 'BarkparkEdgeRuntimeError'
  | 'BarkparkConflictError'
  | 'BarkifactConflictError'

/**
 * Type guard for Barkpark errors that works across bundle boundaries.
 *
 * Matches on the string `code` field (equal to the class name) instead of
 * `instanceof`, so it holds even when pnpm hoisting yields duplicate copies of
 * a class. Pass `code` to narrow to a specific error (e.g.
 * `isBarkparkError(e, 'BarkparkConflictError')`), letting consumers drop the
 * verbose instanceof-or-`err.code` dance and the `as any` casts — the typed
 * overloads below narrow `e` all the way to the matching subclass, so its
 * extra fields (`retryAfterMs`, `serverEtag`, `timeoutMs`, `issues`, …) are
 * reachable without a cast.
 */
/**
 * The response-guard ladder the two STREAMING paths share.
 *
 * `listen()` and `exportDataset()` both bypass the JSON transport — their
 * bodies are streams, not envelopes — so each carried its own copy of
 * auth-check, ok-check, body-check, differing only in a label and (for listen)
 * an extra content-type check. Folding them keeps the two in step and pays for
 * the fetch fix in export.ts (core is on a hard gzipped budget — js/CLAUDE.md
 * "Bundle budget").
 *
 * Every message and error class is reproduced verbatim from the two copies, and
 * the ORDER is preserved exactly: auth, then ok, then content-type (listen
 * only), then body — so a response that fails two checks still reports the same
 * one it reported before.
 *
 * `url` is threaded on the error only when the caller has one, matching what
 * each site already passed.
 *
 * @internal Asserts on a raw `Response` that a consumer never holds. Both
 * streaming entry points — `listen()` and `exportDataset()` — are exported and
 * apply this ladder before handing back a stream, so by the time a caller has
 * anything, the guard has already run. Its precondition ("this Response came
 * from a Barkpark streaming endpoint") is not checkable from outside, so an
 * exported version would be a guard that cannot defend its own contract.
 */
export function assertStreamResponse(
  response: Response,
  label: string,
  opts?: { url?: string; contentType?: string },
): asserts response is Response & { body: ReadableStream<Uint8Array> } {
  const meta = {
    status: response.status,
    ...(opts?.url !== undefined ? { url: opts.url } : {}),
  }
  if (response.status === 401 || response.status === 403) {
    throw new BarkparkAuthError(`${label}: ${response.status} auth failed`, meta)
  }
  if (!response.ok) {
    throw new BarkparkAPIError(`${label}: HTTP ${response.status}`, meta)
  }
  if (opts?.contentType !== undefined) {
    const ct = response.headers.get('content-type') ?? ''
    if (!ct.includes(opts.contentType)) {
      throw new BarkparkAPIError(
        `${label}: expected ${opts.contentType}, got ${ct || '(none)'}`,
        meta,
      )
    }
  }
  if (!response.body) {
    throw new BarkparkAPIError(`${label}: response has no body`, meta)
  }
}

export function isBarkparkError(e: unknown, code: 'BarkparkAPIError'): e is BarkparkAPIError
export function isBarkparkError(e: unknown, code: 'BarkparkAuthError'): e is BarkparkAuthError
export function isBarkparkError(e: unknown, code: 'BarkparkNetworkError'): e is BarkparkNetworkError
export function isBarkparkError(e: unknown, code: 'BarkparkTimeoutError'): e is BarkparkTimeoutError
export function isBarkparkError(e: unknown, code: 'BarkparkRateLimitError'): e is BarkparkRateLimitError
export function isBarkparkError(e: unknown, code: 'BarkparkNotFoundError'): e is BarkparkNotFoundError
export function isBarkparkError(e: unknown, code: 'BarkparkValidationError'): e is BarkparkValidationError
export function isBarkparkError(e: unknown, code: 'BarkparkHmacError'): e is BarkparkHmacError
export function isBarkparkError(
  e: unknown,
  code: 'BarkparkSchemaMismatchError',
): e is BarkparkSchemaMismatchError
export function isBarkparkError(e: unknown, code: 'BarkparkEdgeRuntimeError'): e is BarkparkEdgeRuntimeError
export function isBarkparkError(e: unknown, code: 'BarkparkConflictError'): e is BarkparkConflictError
export function isBarkparkError(e: unknown, code: 'BarkifactConflictError'): e is BarkifactConflictError
export function isBarkparkError(e: unknown, code?: BarkparkErrorCode | (string & {})): e is BarkparkError
export function isBarkparkError(e: unknown, code?: string): e is BarkparkError {
  if (typeof e !== 'object' || e === null) return false
  const c = (e as { code?: unknown }).code
  if (typeof c !== 'string') return false
  return code === undefined || c === code
}
