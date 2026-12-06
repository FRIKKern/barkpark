// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// Seeds the sanity_site_fixture dataset into a booted Barkpark the way a site
// moving from Sanity would: the schema over Barkpark's /v1 API, then every
// document with @sanity/client's own transaction (the Sanity mutate route),
// then a GROQ count read back through the client. Never prints the token.
import fs from 'node:fs'

import { createClient } from '@sanity/client'

function need(name) {
  const v = process.env[name]
  if (!v) {
    console.error(`seed: missing environment variable ${name}`)
    process.exit(2)
  }
  return v
}

const fixture = JSON.parse(
  fs.readFileSync(new URL('../fixture/sanity_site_fixture.json', import.meta.url), 'utf8'),
)
const apiHost = need('NEXT_PUBLIC_SANITY_API_HOST')
const dataset = need('NEXT_PUBLIC_SANITY_DATASET')
const token = need('SANITY_API_WRITE_TOKEN')
if (dataset !== fixture.dataset) {
  console.error(`seed: NEXT_PUBLIC_SANITY_DATASET is ${dataset}, the fixture is ${fixture.dataset}`)
  process.exit(2)
}

async function putSchemas() {
  for (const schema of fixture.schemas) {
    const res = await fetch(`${apiHost}/v1/schemas/${dataset}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(schema),
      signal: AbortSignal.timeout(30_000),
    })
    const text = await res.text()
    if (!res.ok) return `schema ${schema.name}: HTTP ${res.status}: ${text.slice(0, 400)}`
    console.log(`seed: schema ${schema.name}: HTTP ${res.status}`)
  }
  return null
}

const client = createClient({
  projectId: need('NEXT_PUBLIC_SANITY_PROJECT_ID'),
  dataset,
  apiHost,
  useProjectHostname: false,
  apiVersion: '2025-02-19',
  token,
  useCdn: false,
})

// A write creates the dataset row, so a schema refused before the first write
// is retried after it (as tooling/groq-bench/import-barkpark.mjs does).
let schemaError = await putSchemas()
if (schemaError) console.log(`seed: ${schemaError}; retrying after the documents`)

const tx = client.transaction()
for (const doc of fixture.documents) tx.createOrReplace(doc)
// A draft with no published twin: the site reads the published perspective,
// so it must never show it (serve-check asserts that).
for (const doc of fixture.drafts ?? []) tx.createOrReplace(doc)
const result = await tx.commit({ visibility: 'sync' })
console.log(`seed: committed ${result.results.length} mutation(s)`)

if (schemaError) {
  schemaError = await putSchemas()
  if (schemaError) {
    console.error(`seed: ${schemaError}`)
    process.exit(1)
  }
}

const ids = fixture.documents.map((d) => d._id)
const count = await client.fetch('count(*[_id in $ids])', { ids }, { perspective: 'published' })
if (count !== ids.length) {
  console.error(`seed: read back ${count} of ${ids.length} published documents`)
  process.exit(1)
}
console.log(`seed: ${count} published document(s) read back over GROQ`)
