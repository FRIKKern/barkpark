// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import type { BarkparkClientConfig } from './types'
import { scopePrefix } from './scope'
import { request, type TransportMethod, type TransportRequestOptions } from './transport'
import { BarkparkValidationError } from './errors'

/**
 * Escape hatch — returns the raw Response object for callers who need full control.
 * Pass any path relative to config.projectUrl (must start with '/').
 * Headers/body merge with transport defaults (Accept + Auth + request-tag).
 *
 * When the config sets both `workspace` and `project`, the caller-supplied path
 * is prefixed with `scopePrefix(config)` (`/w/<ws>/p/<project>`) so the escape
 * hatch routes through the same scoped surface as the typed read builders.
 * Flat configs leave the path untouched (back-compat). Paths that already carry
 * the scope prefix are left as-is to avoid double-prefixing.
 */
export async function fetchRawDoc(
  config: BarkparkClientConfig,
  path: string,
  init?: RequestInit,
): Promise<Response> {
  if (!path.startsWith('/')) {
    throw new BarkparkValidationError(`fetchRaw path must start with "/"`, { field: 'path' })
  }
  const prefix = scopePrefix(config)
  if (prefix.length > 0 && !path.startsWith(`${prefix}/`) && path !== prefix) {
    path = `${prefix}${path}`
  }
  const method = ((init?.method ?? 'GET') as string).toUpperCase() as TransportMethod
  const opts: TransportRequestOptions = {
    method,
    rawResponse: true,
    kind: method === 'GET' ? 'read' : 'write',
  }
  if (init?.body != null) {
    opts.body = init.body
    opts.rawBody = true
  }
  if (init?.headers) {
    opts.headers =
      init.headers instanceof Headers || Array.isArray(init.headers)
        ? Object.fromEntries(init.headers)
        : init.headers
  }
  if (init?.signal != null) opts.signal = init.signal
  const { data } = await request<Response>(config, path, opts)
  return data
}
