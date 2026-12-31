// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import type {
  BarkparkClientConfig,
  CommitOptions,
  MutateEnvelope,
  MutateResult,
  PatchBuilder,
} from './types'
import { request, type TransportRequestOptions } from './transport'
import { dataPath } from './scope'
import { BarkparkAPIError, BarkparkValidationError } from './errors'

interface PatchState {
  id: string
  type: string
  set: Record<string, unknown>
  setIfMissing: Record<string, unknown>
  unset: string[]
  inc: Record<string, number>
  dec: Record<string, number>
  append: Record<string, unknown[]>
  prepend: Record<string, unknown[]>
  insert?: InsertOp
  diffMatchPatch: Record<string, string>
  ifMatch?: string
}

/**
 * Sanity's positional insert as the mutate API takes it: exactly one anchor
 * path (`before`, `after` or `replace`) and the items to put there.
 *
 * @internal The wire shape of one patch op. A consumer builds it with
 * `patch.insert(at, selector, items)`, never by hand; it is exported only so
 * the transaction builder's patch carries the same type as `createPatch`.
 */
export type InsertOp = { before?: string; after?: string; replace?: string; items: unknown[] }

// System fields Phoenix will not allow in patch.set (content.ex rejects via
// Ecto changesets; we catch at the client boundary for a faster + clearer error).
/**
 * @internal A client-side MIRROR of a server-owned rule, and the server is the
 * authority. Phoenix's Ecto changesets reject these fields regardless; this set
 * exists only to fail faster with a clearer message. Exporting it would invite
 * consumers to branch on a list that can silently drift from what the server
 * actually enforces — the wrong shape of dependency. `createPatch` (exported)
 * already applies it and throws a self-explaining `BarkparkValidationError`.
 */
export const FORBIDDEN_SET_KEYS: ReadonlySet<string> = new Set([
  '_id',
  '_type',
  '_rev',
  '_createdAt',
  '_updatedAt',
  '_draft',
  '_publishedId',
])

/**
 * Assert the append/prepend payload is a list. Shared by {@link createPatch} and the
 * transaction builder's inner patch — four call sites previously carried a verbatim
 * copy of this throw.
 *
 * @internal One argument-shape check lifted out of the patch builders so the
 * four call sites throw identically. It is a fragment of `patch.append` /
 * `patch.prepend`, not a capability on its own — a consumer reaches it by
 * calling those, via the exported `createPatch` or the transaction builder.
 * Using it directly would mean hand-assembling patch ops, which the exported
 * builders exist to prevent.
 */
export function requireItems(op: string, items: unknown): void {
  if (!Array.isArray(items)) {
    throw new BarkparkValidationError(`patch.${op} requires an array of items`, { field: op })
  }
}

/**
 * Translate a Sanity-style array selector to the top-level field the server's
 * field-based append/prepend operates on. Accepts `field` or `field[index]`
 * (the index is positional sugar — append is always the tail, prepend the head);
 * rejects nested/dotted paths the server can't address, and system fields.
 * Shared by {@link createPatch} and the transaction builder so a selector means
 * the same thing in either.
 *
 * @internal Translates a selector into a wire detail of the patch protocol,
 * which is precisely what the exported builders exist to hide. Its output is
 * only usable as input to an op this package assembles, so a consumer holding
 * the returned field name has nowhere supported to put it — `createPatch` and
 * the transaction builder are the supported way to address an array field.
 */
export function selectorField(op: string, selector: string): string {
  if (typeof selector !== 'string' || selector.length === 0) {
    throw new BarkparkValidationError(`patch.${op} requires a field selector`, { field: op })
  }
  const field = selector.replace(/\[[^\]]*\]\s*$/, '')
  if (field.length === 0 || field.includes('.') || field.includes('[')) {
    throw new BarkparkValidationError(
      `patch.${op} supports a top-level array field (e.g. 'tags' or 'tags[-1]'), not '${selector}'`,
      { field: op },
    )
  }
  if (FORBIDDEN_SET_KEYS.has(field)) {
    throw new BarkparkValidationError(`patch.${op} cannot modify system field: ${field}`, {
      field,
    })
  }
  return field
}

/**
 * Check a patch path (an insert anchor or a diffMatchPatch key): a non-empty
 * string whose first key is not a system field. The path is kept as written,
 * keyed segments (`body[_key=="a"].text`) included; the server parses it.
 *
 * @internal A fragment of `patch.insert` / `patch.diffMatchPatch`, shared by
 * `createPatch` and the transaction builder so both refuse the same paths.
 * A consumer reaches it by calling those ops, not directly.
 */
export function checkPath(op: string, path: unknown): void {
  if (typeof path !== 'string' || path.length === 0) {
    throw new BarkparkValidationError(`patch.${op} requires a path`, { field: op })
  }
  const root = path.split(/[.[]/)[0]!
  if (FORBIDDEN_SET_KEYS.has(root)) {
    throw new BarkparkValidationError(`patch.${op} cannot modify system field: ${root}`, {
      field: root,
    })
  }
}

/**
 * Validate one `patch.insert` call and return its wire op. The server takes one
 * insert per patch, so a second call on the same patch throws.
 *
 * @internal The body of `patch.insert`, shared by `createPatch` and the
 * transaction builder. Its output is a wire op only those builders send.
 */
export function insertOp(
  prev: InsertOp | undefined,
  at: unknown,
  selector: string,
  items: unknown[],
): InsertOp {
  if (prev) {
    throw new BarkparkValidationError('patch.insert takes one insert per patch', {
      field: 'insert',
    })
  }
  if (at !== 'before' && at !== 'after' && at !== 'replace') {
    throw new BarkparkValidationError(`patch.insert requires 'before', 'after' or 'replace'`, {
      field: 'insert',
    })
  }
  requireItems('insert', items)
  checkPath('insert', selector)
  return { [at]: selector, items } as InsertOp
}

/**
 * Validate a `patch.diffMatchPatch` call (an object of path → patch text) and
 * merge it into `target`.
 *
 * @internal The body of `patch.diffMatchPatch`, shared by `createPatch` and the
 * transaction builder so both check the same shape before any request.
 */
export function addDiffMatchPatch(target: Record<string, string>, fields: unknown): void {
  if (fields == null || typeof fields !== 'object' || Array.isArray(fields)) {
    throw new BarkparkValidationError('patch.diffMatchPatch requires an object of path→patch', {
      field: 'diffMatchPatch',
    })
  }
  for (const [k, v] of Object.entries(fields)) {
    checkPath('diffMatchPatch', k)
    if (typeof v !== 'string') {
      throw new BarkparkValidationError(`patch.diffMatchPatch requires a string patch (${k})`, {
        field: k,
      })
    }
  }
  Object.assign(target, fields)
}

/**
 * @internal Both patch builders use prototype-free delta maps so any field
 * name can be counted. Validate the whole call before changing the patch.
 */
export function accumulateDelta(
  op: 'inc' | 'dec',
  target: Record<string, number>,
  fields: Record<string, number>,
): void {
  if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) {
    throw new BarkparkValidationError(`patch.${op} requires a plain object of field→number`, {
      field: op,
    })
  }
  const sums: Record<string, number> = Object.create(null)
  for (const [k, v] of Object.entries(fields)) {
    if (FORBIDDEN_SET_KEYS.has(k)) {
      throw new BarkparkValidationError(`patch.${op} cannot modify system field: ${k}`, {
        field: k,
      })
    }
    const sum = typeof v === 'number' ? (target[k] ?? 0) + v : NaN
    if (!Number.isFinite(sum)) {
      throw new BarkparkValidationError(`patch.${op} requires finite number deltas (${k})`, {
        field: k,
      })
    }
    sums[k] = sum
  }
  Object.assign(target, sums)
}

/**
 * Low-level single-document patch builder.
 *
 * Prefer `client.patch(id, type)` in application code. Use this factory when you need
 * to compose a patch without a full client — e.g. inside a helper that only
 * has a config.
 *
 * `.set(fields)` validates + merges into an internal state; `.unset(keys)` removes
 * content keys; `.inc(fields)`/`.dec(fields)` apply numeric deltas; `.insert()` and
 * `.diffMatchPatch()` carry Sanity's positional insert and string patches. `.commit()`
 * POSTs a single-mutation request and returns the resulting {@link MutateResult}.
 *
 * @throws BarkparkValidationError on missing id / forbidden set keys / empty commit.
 */
export function createPatch(
  config: BarkparkClientConfig,
  id: string,
  type: string,
): PatchBuilder {
  // `type` is required by the server: /v1/data/mutate dispatches on
  // `%{"patch" => %{"id" => id, "type" => type}}` and falls through to
  // `{:error, :malformed}` without it (api-v1.md §6), so a patch missing `type` never
  // reaches a document. It is enforced in the type signature rather than by a runtime
  // guard: @barkpark/core sits at its 17 KB gzip cap and the guard did not fit.
  if (typeof id !== 'string' || id.length === 0) {
    throw new BarkparkValidationError('patch requires a non-empty document id', { field: 'id' })
  }

  const state: PatchState = {
    id,
    type,
    set: {},
    setIfMissing: {},
    unset: [],
    inc: Object.create(null),
    dec: Object.create(null),
    append: {},
    prepend: {},
    diffMatchPatch: {},
  }

  const b: PatchBuilder = {
    set(fields) {
      if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) {
        throw new BarkparkValidationError('patch.set requires a plain object', { field: 'set' })
      }
      for (const k of Object.keys(fields)) {
        if (FORBIDDEN_SET_KEYS.has(k)) {
          throw new BarkparkValidationError(`patch.set cannot modify system field: ${k}`, {
            field: k,
          })
        }
      }
      Object.assign(state.set, fields)
      return b
    },

    // Phase-1B: increment/decrement numeric fields. A missing field is treated
    // as 0 server-side. inc/dec compose with set/unset in one commit.
    inc(fields) {
      accumulateDelta('inc', state.inc, fields)
      return b
    },

    dec(fields) {
      accumulateDelta('dec', state.dec, fields)
      return b
    },

    // Phase-1B: write fields only where absent (server uses Map.put_new). Same
    // validation as set() — a plain object, no system fields. set() overrides
    // setIfMissing on the same key when both are in one commit.
    setIfMissing(fields) {
      if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) {
        throw new BarkparkValidationError('patch.setIfMissing requires a plain object', {
          field: 'setIfMissing',
        })
      }
      for (const k of Object.keys(fields)) {
        if (FORBIDDEN_SET_KEYS.has(k)) {
          throw new BarkparkValidationError(`patch.setIfMissing cannot modify system field: ${k}`, {
            field: k,
          })
        }
      }
      Object.assign(state.setIfMissing, fields)
      return b
    },

    // Phase-1B: remove content keys. Validated like set() — an array of strings,
    // none of them a system field — then sent as patch.unset (Phoenix's unset
    // clause also protects the promoted/system fields server-side).
    unset(keys) {
      if (!Array.isArray(keys)) {
        throw new BarkparkValidationError('patch.unset requires an array of field names', {
          field: 'unset',
        })
      }
      for (const k of keys) {
        if (typeof k !== 'string') {
          throw new BarkparkValidationError('patch.unset field names must be strings', {
            field: 'unset',
          })
        }
        if (FORBIDDEN_SET_KEYS.has(k)) {
          throw new BarkparkValidationError(`patch.unset cannot remove system field: ${k}`, {
            field: k,
          })
        }
      }
      for (const k of keys) {
        if (!state.unset.includes(k)) state.unset.push(k)
      }
      return b
    },

    // Sanity's positional insert: items go before, after or in place of the
    // item the path names (`tags[-1]`, `body[_key=="a"]`). One per patch.
    insert(at, selector, items) {
      state.insert = insertOp(state.insert, at, selector, items)
      return b
    },

    // Phase-1B: extend a top-level array field. The server creates the list if
    // the field is absent and leaves a non-array value untouched.
    append(selector, items) {
      requireItems('append', items)
      const field = selectorField('append', selector)
      state.append[field] = (state.append[field] ?? []).concat(items)
      return b
    },

    prepend(selector, items) {
      requireItems('prepend', items)
      const field = selectorField('prepend', selector)
      state.prepend[field] = (state.prepend[field] ?? []).concat(items)
      return b
    },

    // Sanity's diffMatchPatch: {path: patch_toText} applied to the string there.
    diffMatchPatch(fields) {
      addDiffMatchPatch(state.diffMatchPatch, fields)
      return b
    },

    async commit(opts?: CommitOptions): Promise<MutateResult> {
      if (opts?.ifMatch !== undefined) state.ifMatch = opts.ifMatch

      if (
        Object.keys(state.set).length === 0 &&
        Object.keys(state.setIfMissing).length === 0 &&
        state.unset.length === 0 &&
        Object.keys(state.inc).length === 0 &&
        Object.keys(state.dec).length === 0 &&
        Object.keys(state.append).length === 0 &&
        Object.keys(state.prepend).length === 0 &&
        !state.insert &&
        Object.keys(state.diffMatchPatch).length === 0
      ) {
        throw new BarkparkValidationError('patch.commit requires at least one patch op', {
          field: 'set',
        })
      }

      const patchBody: {
        id: string
        type: string
        set: Record<string, unknown>
        setIfMissing?: Record<string, unknown>
        unset?: string[]
        inc?: Record<string, number>
        dec?: Record<string, number>
        append?: Record<string, unknown[]>
        prepend?: Record<string, unknown[]>
        insert?: InsertOp
        diffMatchPatch?: Record<string, string>
        ifMatch?: string
      } = {
        id: state.id,
        type: state.type,
        set: { ...state.set },
      }
      if (Object.keys(state.setIfMissing).length > 0)
        patchBody.setIfMissing = { ...state.setIfMissing }
      if (state.unset.length > 0) patchBody.unset = [...state.unset]
      // Copies: a hook or a retry encodes the body later, and deltas added to the
      // builder in the meantime belong to its next commit, not to this one.
      if (Object.keys(state.inc).length > 0) patchBody.inc = { ...state.inc }
      if (Object.keys(state.dec).length > 0) patchBody.dec = { ...state.dec }
      if (Object.keys(state.append).length > 0) patchBody.append = { ...state.append }
      if (Object.keys(state.prepend).length > 0) patchBody.prepend = { ...state.prepend }
      if (state.insert) patchBody.insert = state.insert
      if (Object.keys(state.diffMatchPatch).length > 0)
        patchBody.diffMatchPatch = { ...state.diffMatchPatch }
      if (state.ifMatch !== undefined) patchBody.ifMatch = state.ifMatch

      const body = { mutations: [{ patch: patchBody }] }

      const reqOpts: TransportRequestOptions = {
        method: 'POST',
        body,
        kind: 'write',
      }
      if (opts?.idempotencyKey !== undefined && opts.idempotencyKey.length > 0) {
        reqOpts.headers = { 'Idempotency-Key': opts.idempotencyKey }
      }
      if (opts?.retry === true) {
        reqOpts.retryPolicy = 'on-idempotency-key'
      }
      // Forward the documented per-call timeout override (CommitOptions.timeoutMs).
      if (opts?.timeoutMs !== undefined) {
        reqOpts.timeoutMs = opts.timeoutMs
      }

      const { data } = await request<MutateEnvelope>(
        config,
        `${dataPath(config, 'mutate')}`,
        reqOpts,
      )

      // `?.[0]`: a malformed 2xx that omits `results` would make `results[0]`
      // throw a raw TypeError, bypassing the typed BarkparkAPIError below that
      // is meant to handle exactly a missing/empty results set.
      const first = data.results?.[0]
      if (first === undefined) {
        throw new BarkparkAPIError('mutate response missing results[0]', {
          status: 200,
          body: data,
        })
      }
      // [publish-warnings-dropped] Same carry-through as publish.ts's onlyResult
      // (kept inline rather than imported so this file's typed BarkparkAPIError
      // — status + body, which the validation-flavoured helper does not raise —
      // stays the empty-results signal). The batch is this one patch, so the
      // envelope's advisories are this result's. Omitted when there are none.
      return data.warnings?.length ? { ...first, warnings: data.warnings } : first
    },
  }

  return b
}
