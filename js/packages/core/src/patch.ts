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

/**
 * @internal The op bag one patch accumulates. Shared by {@link createPatch} and
 * the transaction builder's inner patch so both send the same wire shape;
 * consumers fill it through those builders, never by hand.
 */
export interface PatchOps {
  set: Record<string, unknown>
  setIfMissing: Record<string, unknown>
  unset: string[]
  inc: Record<string, number>
  dec: Record<string, number>
  append: Record<string, unknown[]>
  prepend: Record<string, unknown[]>
  diffMatchPatch: Record<string, string>
  insert?: { before?: string; after?: string; replace?: string; items: unknown[] }
}

/**
 * @internal The `patch` object of one mutation on the wire: a protocol detail
 * the builders produce. A consumer reads results, never this request shape.
 */
export type PatchWire = { id: string; type: string; ifMatch?: string } & Partial<PatchOps>

/** @internal A fresh, empty {@link PatchOps}; only the two patch builders start one. */
export const newOps = (): PatchOps => ({
  set: {},
  setIfMissing: {},
  unset: [],
  inc: {},
  dec: {},
  append: {},
  prepend: {},
  diffMatchPatch: {},
})

/**
 * Assemble the wire op: `set` always (the server dispatches on it), every other
 * op only when it holds something. `null` when the patch holds nothing, so each
 * builder throws its own empty-patch error.
 *
 * @internal Shared by {@link createPatch} and the transaction builder so a patch
 * means the same bytes in either; consumers commit through those builders.
 */
export function patchWire(
  id: string,
  type: string,
  ops: PatchOps,
  ifMatch?: string,
): PatchWire | null {
  const wire: PatchWire = { id, type, set: ops.set }
  let any = false
  for (const [k, v] of Object.entries(ops)) {
    if (Object.keys(v).length > 0) {
      Object.assign(wire, { [k]: v })
      any = true
    }
  }
  if (ifMatch !== undefined) wire.ifMatch = ifMatch
  return any ? wire : null
}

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

// A Sanity patch path (`tags[-1]`, `body[_key=="a"].text`) must start with a
// field name that is not a system field; the server parses the rest.
const checkPath = (op: string, path: unknown): void => {
  const root = typeof path === 'string' ? path.split(/[.[]/)[0] : ''
  if (!root) {
    throw new BarkparkValidationError(`patch.${op} requires a field path (e.g. 'tags[-1]')`, {
      field: op,
    })
  }
  if (FORBIDDEN_SET_KEYS.has(root)) {
    throw new BarkparkValidationError(`patch.${op} cannot modify system field: ${root}`, {
      field: root,
    })
  }
}

/**
 * Record Sanity's positional insert (`{before|after|replace: path, items}`).
 * The server applies one anchor per patch, so a second insert in the same
 * patch throws: put it in its own patch.
 *
 * @internal The body of `patch.insert`, shared by {@link createPatch} and the
 * transaction builder so both check the same shape; a consumer calls
 * `patch.insert` on either builder instead.
 */
export function addInsert(
  ops: PatchOps,
  at: 'before' | 'after' | 'replace',
  selector: string,
  items: unknown[],
): void {
  if (at !== 'before' && at !== 'after' && at !== 'replace') {
    throw new BarkparkValidationError(
      "patch.insert position must be 'before', 'after' or 'replace'",
      { field: 'insert' },
    )
  }
  requireItems('insert', items)
  checkPath('insert', selector)
  if (ops.insert) {
    throw new BarkparkValidationError(
      'patch.insert takes one insert per patch; put the next one in its own patch',
      { field: 'insert' },
    )
  }
  ops.insert = { [at]: selector, items } as NonNullable<PatchOps['insert']>
}

/**
 * Merge Sanity `diffMatchPatch` fields (`{path: patch_toText}`) after checking
 * each path and that each patch is a string.
 *
 * @internal The body of `patch.diffMatchPatch`, shared by {@link createPatch}
 * and the transaction builder; a consumer calls `patch.diffMatchPatch` instead.
 */
export function addDmp(ops: PatchOps, fields: Record<string, string>): void {
  if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) {
    throw new BarkparkValidationError(
      'patch.diffMatchPatch requires an object of path: patch text',
      { field: 'diffMatchPatch' },
    )
  }
  for (const [k, v] of Object.entries(fields)) {
    checkPath('diffMatchPatch', k)
    if (typeof v !== 'string') {
      throw new BarkparkValidationError(`patch.diffMatchPatch requires patch text for ${k}`, {
        field: k,
      })
    }
  }
  Object.assign(ops.diffMatchPatch, fields)
}

/**
 * Low-level single-document patch builder.
 *
 * Prefer `client.patch(id, type)` in application code. Use this factory when you need
 * to compose a patch without a full client — e.g. inside a helper that only
 * has a config.
 *
 * `.set(fields)` validates + merges into an internal state; `.unset(keys)` removes
 * content keys; `.inc(fields)`/`.dec(fields)` apply numeric deltas (Phase-1B);
 * `.insert(at, path, items)` and `.diffMatchPatch(fields)` carry Sanity's positional
 * insert and string patches. `.commit()` POSTs a single-mutation request and returns
 * the resulting {@link MutateResult}.
 *
 * @throws BarkparkValidationError on missing id / forbidden set keys / a bad insert or
 *   diffMatchPatch shape / empty commit.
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

  const state = newOps()

  // Shared validation for inc/dec: a plain object of field→finite-number deltas,
  // no system fields (mirrors set()'s FORBIDDEN_SET_KEYS guard).
  const validateDelta = (op: string, fields: Record<string, number>): void => {
    if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) {
      throw new BarkparkValidationError(`patch.${op} requires a plain object of field→number`, {
        field: op,
      })
    }
    for (const [k, v] of Object.entries(fields)) {
      if (FORBIDDEN_SET_KEYS.has(k)) {
        throw new BarkparkValidationError(`patch.${op} cannot modify system field: ${k}`, {
          field: k,
        })
      }
      if (typeof v !== 'number' || !Number.isFinite(v)) {
        throw new BarkparkValidationError(`patch.${op} requires finite number deltas (${k})`, {
          field: k,
        })
      }
    }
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
      validateDelta('inc', fields)
      Object.assign(state.inc, fields)
      return b
    },

    dec(fields) {
      validateDelta('dec', fields)
      Object.assign(state.dec, fields)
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

    // Sanity's positional insert: one anchor path (keyed `items[_key=="a"]` or
    // indexed `tags[-1]`) per patch, applied server-side.
    insert(at, selector, items) {
      addInsert(state, at, selector, items)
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

    // Sanity's diffMatchPatch: `{path: patch_toText}`, merged server-side into
    // the string the document holds now.
    diffMatchPatch(fields) {
      addDmp(state, fields)
      return b
    },

    async commit(opts?: CommitOptions): Promise<MutateResult> {
      const patchBody = patchWire(id, type, state, opts?.ifMatch)
      if (!patchBody) {
        throw new BarkparkValidationError(
          'patch.commit requires at least one set() / setIfMissing() / unset() / inc() / dec() / append() / prepend() / insert() / diffMatchPatch() call before commit',
          { field: 'set' },
        )
      }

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
