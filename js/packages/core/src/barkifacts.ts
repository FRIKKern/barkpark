// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { BarkparkConflictError, BarkparkValidationError } from './errors'
import { assertPaging } from './filter-builder'
import { scopePrefix } from './scope'
import { request, type TransportRequestOptions } from './transport'
import type { BarkparkClientConfig } from './types'
import { assertSegment } from './util/guards'

export type BarkifactCapabilityName = 'db'

export type BarkifactCapabilities =
  | string[]
  | {
      capabilities?: string[]
      db?: { read?: string[]; write?: string[]; [key: string]: unknown }
      [key: string]: unknown
    }

export type BarkifactCapabilitiesInput =
  | BarkifactCapabilityName[]
  | { capabilities?: BarkifactCapabilityName[]; db?: { read?: string[]; write?: string[] } }

export type BarkifactVisibility = 'private' | 'workspace'

export interface BarkifactFileMetadata {
  path: string
  contentType: string
  size: number
}

/** UTF-8 text. Up to 64 KB is stored inline; larger text, up to 16 MB, as a media asset. */
export interface BarkifactTextFile extends BarkifactFileMetadata {
  text: string
}

/** Bytes in standard padded base64, up to 15 MB. Always stored as a media asset. */
export interface BarkifactBinaryFile extends BarkifactFileMetadata {
  base64: string
}

/** A file to publish. `size` is the byte length of the text or of the decoded bytes. */
export type BarkifactFileInput = BarkifactTextFile | BarkifactBinaryFile

/**
 * One file read by path. UTF-8 text without null bytes comes back as `text`,
 * whether it is stored inline or as an asset; other bytes come back as `base64`.
 */
export type BarkifactFileContent = (BarkifactTextFile | BarkifactBinaryFile) & BarkifactUntrusted

interface BarkifactUntrusted {
  untrusted: true
  notice: string
}

interface BarkifactMetadata {
  description: string | null
  icon: string | null
  capabilities: BarkifactCapabilities | null
  contract: Record<string, unknown> | null
  typeRef: string | null
  visibility: BarkifactVisibility
}

interface BarkifactReceiptMetadata extends Pick<
  BarkifactMetadata,
  'description' | 'icon' | 'visibility'
> {
  id: string
  rev: string
  title: string
  files: BarkifactFileMetadata[]
  createdAt: string
  updatedAt: string
}

export interface BarkifactReceipt extends BarkifactReceiptMetadata, BarkifactUntrusted {}

export interface BarkifactDetail extends BarkifactReceipt, BarkifactMetadata {
  entry: string
  /** `text` is present for inline text. Read other files with `readFile`. */
  files: Array<BarkifactFileMetadata & { text?: string }>
}

export interface BarkifactPublishInput extends Partial<Omit<BarkifactMetadata, 'capabilities'>> {
  capabilities?: BarkifactCapabilitiesInput | null
  /** The HTML served as index.html. */
  entry: string
  /**
   * Overrides the HTML title. When omitted, the API uses the first nonblank
   * `<title>` in the first 8192 bytes.
   */
  title?: string
  /**
   * At most 255 files per request. A version holds at most 511 files, counting
   * index.html, and 256 MB in all.
   */
  files?: BarkifactFileInput[]
}

export interface BarkifactUpdateInput extends Partial<Omit<BarkifactPublishInput, 'files'>> {
  ifRev: string
  /**
   * true makes the new revision hold exactly the files sent (index.html aside)
   * and drops the rest, as `bp barkifact publish --dir` does. The default keeps
   * omitted files. Earlier revisions keep theirs, so a rollback restores them.
   */
  replaceFiles?: boolean
  /**
   * Add or replace files; omitted files are kept. Use null in the map or text: null
   * in the list to remove a file. Replacing a file may switch it between inline
   * text and an asset.
   */
  files?:
    | Array<BarkifactFileInput | { path: string; text: null }>
    | Record<
        string,
        | (Omit<BarkifactTextFile, 'path'> & { path?: string })
        | (Omit<BarkifactBinaryFile, 'path'> & { path?: string })
        | null
      >
}

export interface BarkifactListOptions {
  limit?: number
  cursor?: string
  signal?: AbortSignal
}

export interface BarkifactListResult extends BarkifactUntrusted {
  barkifacts: BarkifactReceiptMetadata[]
  nextCursor: string | null
}

export interface BarkifactVersion {
  rev: string
  inserted_at: string
  actor: { kind: string | null; id: string | null; label: string | null }
  action: 'publish'
  title: string
}

export interface BarkifactDeleteResult extends BarkifactUntrusted {
  id: string
  deleted: false
  needsHuman: true
  confirmUrl: string
}

export interface BarkifactsClient {
  publish(input: BarkifactPublishInput): Promise<BarkifactReceipt>
  /** Throws BarkifactConflictError with the live receipt if ifRev is stale. */
  update(id: string, input: BarkifactUpdateInput): Promise<BarkifactReceipt>
  read(id: string): Promise<BarkifactDetail>
  readFile(id: string, path: string): Promise<BarkifactFileContent>
  list(opts?: BarkifactListOptions): Promise<BarkifactListResult>
  versions(id: string): Promise<BarkifactUntrusted & { versions: BarkifactVersion[] }>
  files(id: string): Promise<BarkifactUntrusted & { files: BarkifactFileMetadata[] }>
  /** Returns a Studio confirmation link. Studio handles the deletion. */
  delete(id: string): Promise<BarkifactDeleteResult>
}

/** A stale Barkifact revision. Read live.rev before retrying with a new ifRev. */
export class BarkifactConflictError extends BarkparkConflictError {
  constructor(
    error: BarkparkConflictError,
    readonly live: BarkifactReceipt,
  ) {
    super(error.message, {
      ...error,
      code: 'BarkifactConflictError',
      serverDoc: live,
      cause: error,
    })
  }
}

/** @internal Bound to the validated config of the parent client. Call client.barkifacts instead. */
export function createBarkifactsClient(config: BarkparkClientConfig): BarkifactsClient {
  const scope = scopePrefix(config)

  async function send<T>(
    suffix: string,
    opts?: TransportRequestOptions,
    query = new URLSearchParams(),
  ): Promise<T> {
    if (!scope) {
      throw new BarkparkValidationError('Barkifacts require a workspace and project', {
        field: 'project',
      })
    }
    if (config.dataset) query.set('dataset', config.dataset)
    const path = `${scope}/v1/barkifacts${suffix}${query.size ? `?${query}` : ''}`
    const { data } = await request<T>(config, path, opts)
    return data
  }

  async function item<T>(
    id: string,
    suffix = '',
    opts?: TransportRequestOptions,
    query?: URLSearchParams,
  ): Promise<T> {
    assertSegment(id, 'id')
    return send(`/${encodeURIComponent(id)}${suffix}`, opts, query)
  }

  return {
    publish(input) {
      return send('', { method: 'POST', kind: 'write', body: input })
    },
    async update(id, input) {
      try {
        return await item(id, '', { method: 'PUT', kind: 'write', body: input })
      } catch (error) {
        if (
          error instanceof BarkparkConflictError &&
          error.status === 409 &&
          error.serverCode === 'rev_mismatch'
        ) {
          const body = error.body as (BarkifactReceipt & { error?: unknown }) | undefined
          if (body?.id === id && typeof body.rev === 'string') {
            const live = { ...body }
            delete live.error
            throw new BarkifactConflictError(error, live)
          }
        }
        throw error
      }
    },
    read(id) {
      return item(id)
    },
    readFile(id, path) {
      return item(id, '', undefined, new URLSearchParams({ path }))
    },
    async list(opts) {
      assertPaging(opts?.limit)
      const query = new URLSearchParams()
      if (opts?.limit !== undefined) query.set('limit', String(opts.limit))
      if (opts?.cursor !== undefined) query.set('cursor', opts.cursor)
      return send('', opts?.signal ? { signal: opts.signal } : undefined, query)
    },
    versions(id) {
      return item(id, '/versions')
    },
    files(id) {
      return item(id, '/files')
    },
    delete(id) {
      return item(id, '', { method: 'DELETE', kind: 'write' })
    },
  }
}
