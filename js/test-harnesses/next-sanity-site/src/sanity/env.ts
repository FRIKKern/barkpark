// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The project settings, the only lines a Sanity site changes to read from
// Barkpark instead of Sanity (docs/contracts/groq-query.md, "Client
// configuration"). The names are the ones the next-sanity templates use, plus
// the API host, which a Sanity project never sets because it is implied.
function need(name: string, value: string | undefined): string {
  if (!value) throw new Error(`Missing environment variable: ${name}`)
  return value
}

export const projectId = need(
  'NEXT_PUBLIC_SANITY_PROJECT_ID',
  process.env.NEXT_PUBLIC_SANITY_PROJECT_ID,
)
export const dataset = need('NEXT_PUBLIC_SANITY_DATASET', process.env.NEXT_PUBLIC_SANITY_DATASET)
export const apiHost = need('NEXT_PUBLIC_SANITY_API_HOST', process.env.NEXT_PUBLIC_SANITY_API_HOST)
export const apiVersion = process.env.NEXT_PUBLIC_SANITY_API_VERSION || '2025-02-19'
// Server-only. Barkpark answers an unshared dataset 403 without a token, where
// Sanity answers a public dataset anonymously.
export const token = process.env.SANITY_API_READ_TOKEN
