// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import 'server-only'

// Web Crypto HMAC verification via @barkpark/core — no node:crypto, so this
// handler runs in the Edge runtime too. Parse + freshness stay local to keep the
// distinct `bad_signature` / `stale` responses; core does the HMAC compare.
import { verifyWebhookSignature, type VerifyWebhookOptions } from '@barkpark/core'

import type { WebhookConfig, WebhookHandlers, WebhookPayload } from './types'

export type { WebhookConfig, WebhookHandlers, WebhookPayload } from './types'

const SIG_HEADER = 'x-barkpark-signature'
const DELIVERY_HEADER = 'x-barkpark-delivery-id'
const DEFAULT_TOLERANCE_S = 300
const DEDUP_LRU_SIZE = 512
const DEFAULT_MAX_BODY_BYTES = 4 * 1024 * 1024
const TOO_LARGE = Symbol('too_large')

/**
 * Read the body as text, refusing past `max` bytes WITHOUT buffering the rest:
 * a declared Content-Length over the cap is refused before a byte is read, and
 * a chunked/undeclared body is counted as it streams and cancelled at the cap.
 * The HMAC can only be checked over the whole body, so this cap is what keeps
 * an unauthenticated sender from making the handler hold an arbitrary amount.
 */
async function readBodyCapped(req: Request, max: number): Promise<string | typeof TOO_LARGE> {
  const declared = Number(req.headers.get('content-length'))
  if (Number.isFinite(declared) && declared > max) return TOO_LARGE
  if (req.body === null) return ''
  const reader = req.body.getReader()
  const chunks: Uint8Array[] = []
  let total = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    total += value.byteLength
    if (total > max) {
      await reader.cancel().catch(() => undefined)
      return TOO_LARGE
    }
    chunks.push(value)
  }
  const bytes = new Uint8Array(total)
  let at = 0
  for (const c of chunks) {
    bytes.set(c, at)
    at += c.byteLength
  }
  return new TextDecoder().decode(bytes)
}

function parseSignatureHeader(raw: string | null): { t: number; v1: string } | null {
  if (raw === null) return null
  let t: number | null = null
  let v1: string | null = null
  for (const part of raw.split(',')) {
    const trimmed = part.trim()
    if (trimmed.startsWith('t=')) {
      const n = Number(trimmed.slice(2))
      if (!Number.isFinite(n) || n <= 0) return null
      t = Math.floor(n)
    } else if (trimmed.startsWith('v1=')) {
      const hex = trimmed.slice(3)
      if (hex.length === 0 || !/^[0-9a-f]+$/i.test(hex)) return null
      v1 = hex.toLowerCase()
    }
  }
  if (t === null || v1 === null) return null
  return { t, v1 }
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8' },
  })
}

function validateConfig(cfg: WebhookConfig): void {
  if (cfg === null || typeof cfg !== 'object') {
    throw new TypeError('createWebhookHandler: config must be an object')
  }
  if (typeof cfg.secret !== 'string' || cfg.secret.length === 0) {
    throw new TypeError('createWebhookHandler: secret must be a non-empty string')
  }
  if (
    cfg.previousSecret !== undefined &&
    (typeof cfg.previousSecret !== 'string' || cfg.previousSecret.length === 0)
  ) {
    throw new TypeError('createWebhookHandler: previousSecret must be a non-empty string when set')
  }
  if (typeof cfg.onMutation !== 'function') {
    throw new TypeError('createWebhookHandler: onMutation must be a function')
  }
  if (
    cfg.toleranceSeconds !== undefined &&
    (typeof cfg.toleranceSeconds !== 'number' || cfg.toleranceSeconds <= 0)
  ) {
    throw new TypeError('createWebhookHandler: toleranceSeconds must be a positive number')
  }
  if (
    cfg.maxBodyBytes !== undefined &&
    (typeof cfg.maxBodyBytes !== 'number' || !(cfg.maxBodyBytes > 0))
  ) {
    throw new TypeError('createWebhookHandler: maxBodyBytes must be a positive number')
  }
}

/**
 * Creates an App Router-compatible webhook handler.
 *
 * Verifies an HMAC-SHA256 signature over `t.body`, enforces a ±5-minute
 * freshness window, dedupes replays via this handler's own delivery-id LRU, and
 * invokes `cfg.onMutation` exactly once per unique delivery.
 *
 * Contract:
 *   POST /your/route
 *     Header  x-barkpark-signature: t=<unix>,v1=<hex>      (HMAC-SHA256 of `t.body`)
 *     Header  x-barkpark-delivery-id: <id>                 (optional; falls back to body.deliveryId)
 *     Body    application/json
 *   Responses (JSON)
 *     200 { ok: true }                onMutation succeeded
 *     200 { deduped: true }           delivery id seen recently
 *     401 { error: 'bad_signature' }  missing/invalid HMAC
 *     401 { error: 'stale' }          timestamp ±5min outside server clock
 *     400 { error: 'bad_request' }    body unreadable / non-JSON
 *     413 { error: 'payload_too_large' } body over `maxBodyBytes` (default 4 MiB)
 *     500 { error: 'handler_failed' } onMutation threw
 *
 *   GET → 405 { error: 'method_not_allowed' }
 *
 * @param cfg — {@link WebhookConfig} with at minimum `secret` + `onMutation`.
 * @returns `{ POST, GET }` handlers — re-export from an App Router `route.ts`.
 * @throws TypeError at factory time when `cfg` is malformed.
 *
 * @example
 * // app/api/barkpark/webhook/route.ts
 * import { createWebhookHandler } from '@barkpark/nextjs/webhook'
 * import { revalidateBarkpark } from '@barkpark/nextjs/revalidate'
 *
 * export const { POST, GET } = createWebhookHandler({
 *   secret: process.env.BARKPARK_WEBHOOK_SECRET!,
 *   onMutation: (payload) => revalidateBarkpark(payload),
 * })
 *
 * @see {@link WebhookConfig}
 * @see {@link WebhookPayload}
 */
export function createWebhookHandler(cfg: WebhookConfig): WebhookHandlers {
  validateConfig(cfg)
  const toleranceSeconds =
    typeof cfg.toleranceSeconds === 'number' && cfg.toleranceSeconds > 0
      ? Math.floor(cfg.toleranceSeconds)
      : DEFAULT_TOLERANCE_S
  const maxBodyBytes =
    typeof cfg.maxBodyBytes === 'number' && cfg.maxBodyBytes > 0
      ? Math.floor(cfg.maxBodyBytes)
      : DEFAULT_MAX_BODY_BYTES

  // Dedup state belongs to THIS handler. Barkpark sends the event id as the
  // delivery id, so two routes in one app receive the same id for the same
  // event; shared module state would answer the second `deduped` and its
  // onMutation would never run. Two structures, because a delivery id is only a
  // TRUE duplicate once its onMutation has fully SETTLED — committing on arrival
  // races two concurrent deliveries of the same id (the 2nd would short-circuit
  // to deduped while the 1st is still in flight and might fail + roll back,
  // silently losing a revalidation).
  //
  //   settledDeliveries — ids whose onMutation SUCCEEDED. LRU-bounded (~512 keys ≈
  //     a few KB; fine for serverless instance memory). A hit here is a genuine
  //     re-delivery → dedupe.
  //   inFlightDeliveries — id → promise that resolves `true` iff its onMutation
  //     succeeds. A concurrent same-id delivery awaits this instead of assuming a
  //     duplicate: if the first succeeds we dedupe; if it fails + rolls back we run
  //     onMutation ourselves so the revalidation is never dropped. Entries are
  //     always deleted when the delivery settles, so this map stays transient.
  //
  // P1-k duplicates are also dropped server-side by Phoenix; this is
  // belt-and-suspenders for at-least-once retry storms hitting one warm instance.
  const settledDeliveries = new Set<string>()
  const inFlightDeliveries = new Map<string, Promise<boolean>>()

  const recordSettled = (id: string): void => {
    settledDeliveries.add(id)
    if (settledDeliveries.size > DEDUP_LRU_SIZE) {
      const oldest = settledDeliveries.values().next().value
      if (oldest !== undefined) settledDeliveries.delete(oldest)
    }
  }

  const POST = async (req: Request): Promise<Response> => {
    const parsedSig = parseSignatureHeader(req.headers.get(SIG_HEADER))
    if (parsedSig === null) return json(401, { error: 'bad_signature' })

    const nowSec = Math.floor(Date.now() / 1000)
    if (Math.abs(nowSec - parsedSig.t) > toleranceSeconds) {
      return json(401, { error: 'stale' })
    }

    let rawBody: string
    try {
      const read = await readBodyCapped(req, maxBodyBytes)
      if (read === TOO_LARGE) return json(413, { error: 'payload_too_large' })
      rawBody = read
    } catch {
      return json(400, { error: 'bad_request' })
    }

    // Freshness already passed above (→ `stale`), so a false here is HMAC-only.
    // Pass the same `nowSec` so core's internal freshness check stays consistent.
    const verifyOpts: VerifyWebhookOptions = {
      body: rawBody,
      signature: req.headers.get(SIG_HEADER),
      secret: cfg.secret,
      toleranceSeconds,
      nowSeconds: nowSec,
    }
    if (cfg.previousSecret !== undefined) verifyOpts.previousSecret = cfg.previousSecret
    const ok = await verifyWebhookSignature(verifyOpts)
    if (!ok) return json(401, { error: 'bad_signature' })

    let payload: WebhookPayload
    try {
      const parsed = rawBody.length === 0 ? {} : JSON.parse(rawBody)
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return json(400, { error: 'bad_request' })
      }
      payload = parsed as WebhookPayload
    } catch {
      return json(400, { error: 'bad_request' })
    }

    // An empty header is no id: it falls back to the body, like an absent one.
    const headerId = req.headers.get(DELIVERY_HEADER)
    const deliveryId =
      headerId !== null && headerId.length > 0
        ? headerId
        : typeof payload.deliveryId === 'string' && payload.deliveryId.length > 0
          ? payload.deliveryId
          : null

    // Dedup + concurrency guard (only meaningful with a delivery id). The checks
    // below run synchronously — no `await` between the settled/in-flight reads
    // and the reservation `set` — so the first concurrent arriver reserves before
    // it yields at `await cfg.onMutation`, and any later same-id delivery observes
    // that reservation.
    if (deliveryId !== null) {
      // Genuine re-delivery after a prior success → drop as a duplicate.
      if (settledDeliveries.has(deliveryId)) {
        return json(200, { deduped: true })
      }
      // A concurrent delivery of the same id is already running. Await its
      // outcome instead of committing up front: succeeded → we're a true
      // duplicate; failed + rolled back → fall through and run onMutation
      // ourselves so the revalidation is never silently lost.
      const pending = inFlightDeliveries.get(deliveryId)
      if (pending !== undefined) {
        const firstSucceeded = await pending
        if (firstSucceeded) return json(200, { deduped: true })
      }
    }

    // Reserve: register an in-flight promise so a concurrent same-id delivery
    // awaits us rather than racing. We FINALIZE (record as settled) only after
    // onMutation succeeds — a failure rolls the reservation back so a retry
    // re-runs (at-least-once correctness).
    let settle: (ok: boolean) => void = () => {}
    if (deliveryId !== null) {
      inFlightDeliveries.set(
        deliveryId,
        new Promise<boolean>((resolve) => {
          settle = resolve
        }),
      )
    }

    try {
      await cfg.onMutation(payload)
    } catch {
      // onMutation threw → 500 is retryable and Barkpark will redeliver. Roll the
      // reservation back (do NOT record it as settled) so the redelivery — and
      // any concurrent same-id delivery awaiting us — re-invokes onMutation
      // instead of being swallowed as a duplicate.
      if (deliveryId !== null) {
        inFlightDeliveries.delete(deliveryId)
        settle(false)
      }
      return json(500, { error: 'handler_failed' })
    }

    if (deliveryId !== null) {
      recordSettled(deliveryId)
      inFlightDeliveries.delete(deliveryId)
      settle(true)
    }
    return json(200, { ok: true })
  }

  const GET = async (_req: Request): Promise<Response> => json(405, { error: 'method_not_allowed' })

  return { POST, GET }
}
