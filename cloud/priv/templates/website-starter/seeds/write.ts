/**
 * Writes the sample content to Barkpark. Used by `seed.ts`.
 *
 * Barkpark asks a person to review a stored draft before it goes live. A NEW
 * document needs no review when it is created and published in one request, so
 * that is how the samples are written, one request per document. A document that
 * is already there may have your edits in it: it is left exactly as it is, and
 * you can run the seed again at any time. A sample you deleted is written and
 * published again.
 *
 * Plain `fetch`, no `@barkpark/*` import: it works with any version of them.
 */

const API = process.env.BARKPARK_API_URL ?? 'http://localhost:4000'
const DATASET = process.env.BARKPARK_DATASET ?? 'production'
const TOKEN = process.env.BARKPARK_TOKEN ?? 'barkpark-dev-token'
// Set BARKPARK_WORKSPACE / BARKPARK_PROJECT to the slugs you created in Studio.
// When both are set, requests are scoped to /w/<workspace>/p/<project>/v1/...;
// otherwise they fall back to the flat /v1/... routes.
const WORKSPACE = process.env.BARKPARK_WORKSPACE ?? 'default'
const PROJECT = process.env.BARKPARK_PROJECT ?? 'default'
const SCOPE = WORKSPACE && PROJECT ? `/w/${WORKSPACE}/p/${PROJECT}` : ''

export interface SeedDocument {
  _id: string
  _type: string
  [field: string]: unknown
}

type Stored = 'none' | 'live' | 'draft'

async function request(path: string, body?: unknown): Promise<Response> {
  return fetch(`${API}${SCOPE}/v1/data/${path}`, {
    method: body === undefined ? 'GET' : 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${TOKEN}` },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
}

async function failure(what: string, res: Response): Promise<Error> {
  return new Error(`${what} failed: ${res.status} ${await res.text()}`)
}

async function exists(doc: SeedDocument, perspective: 'published' | 'drafts'): Promise<boolean> {
  const res = await request(
    `doc/${DATASET}/${encodeURIComponent(doc._type)}/${encodeURIComponent(doc._id)}?perspective=${perspective}`,
  )
  if (res.status === 404) return false
  if (!res.ok) throw await failure(`looking for ${doc._id}`, res)
  return true
}

async function stored(doc: SeedDocument): Promise<Stored> {
  if (await exists(doc, 'published')) return 'live'
  return (await exists(doc, 'drafts')) ? 'draft' : 'none'
}

/** Writes one document if it is new. Returns what was there before. */
async function write(doc: SeedDocument, publish: boolean): Promise<Stored> {
  const before = await stored(doc)
  if (before !== 'none') return before
  const mutations: unknown[] = [{ create: doc }]
  if (publish) mutations.push({ publish: { id: doc._id, type: doc._type } })
  const res = await request(`mutate/${DATASET}`, { mutations })
  if (!res.ok) throw await failure(`writing ${doc._id}`, res)
  return 'none'
}

/** Writes the sample documents: `live` ones published, `drafts` as drafts. */
export async function seed(content: { live: SeedDocument[]; drafts?: SeedDocument[] }): Promise<void> {
  console.log(`Seeding ${API}${SCOPE} (dataset: ${DATASET})...`)
  const count = { published: 0, drafts: 0, kept: 0 }
  const waiting: SeedDocument[] = []

  for (const doc of content.live) {
    const before = await write(doc, true)
    if (before === 'none') count.published += 1
    else count.kept += 1
    if (before === 'draft') waiting.push(doc)
  }
  for (const doc of content.drafts ?? []) {
    if ((await write(doc, false)) === 'none') count.drafts += 1
    else count.kept += 1
  }

  console.log(
    `Seeded ${count.published} published and ${count.drafts} draft documents. ` +
      `${count.kept} were already there and are unchanged.`,
  )
  if (waiting.length > 0) {
    console.error(
      `\n${waiting.length} of them are drafts that are not published, so the site does not show them.\n` +
        `Open each one in Studio (${API}/studio), read the review and publish it:\n` +
        waiting.map((doc) => `  ${doc._type} ${doc._id}`).join('\n'),
    )
    process.exitCode = 1
  }
}
