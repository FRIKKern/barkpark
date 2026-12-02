// Loads the exported documents into a fresh Barkpark dataset through the
// Sanity-shaped write API (what a site moving from Sanity would use):
// the three schemas first, then createOrReplace in batches, then a per-type
// count check against the export. Never prints the token.
import fs from 'node:fs'
import path from 'node:path'
import {API_VERSION, groqUrl, request, need} from './lib.mjs'

const base = need('BP_BASE') // e.g. http://localhost:4000/w/default/p/default
const token = need('BP_TOKEN')
const dataset = need('BP_DATASET')
const work = process.argv[2] || 'work'
const here = path.dirname(new URL(import.meta.url).pathname)

const docs = JSON.parse(fs.readFileSync(path.join(work, 'docs.json'), 'utf8'))
const source = JSON.parse(fs.readFileSync(path.join(work, 'source.json'), 'utf8'))
const schemas = JSON.parse(fs.readFileSync(path.join(here, 'schemas.json'), 'utf8'))
const auth = {authorization: `Bearer ${token}`, 'content-type': 'application/json'}

async function post(url, payload) {
  const res = await request(url, {method: 'POST', headers: auth, body: JSON.stringify(payload)})
  return {status: res.status, text: res.text}
}

function fail(what, res) {
  console.error(`${what}: HTTP ${res.status}: ${res.text.slice(0, 600)}`)
  process.exit(1)
}

// Writes create the dataset row; schemas go first so the documents land typed.
async function putSchemas() {
  for (const s of schemas) {
    const res = await post(`${base}/v1/schemas/${dataset}`, s)
    if (res.status >= 300) return res
    console.log(`schema ${s.name}: HTTP ${res.status}`)
  }
  return null
}

let schemaFailure = await putSchemas()
if (schemaFailure) console.log(`schemas before first write: HTTP ${schemaFailure.status}, retrying after the import`)

const mutateUrl = `${base}/${API_VERSION}/data/mutate/${dataset}`
const BATCH = 50
for (let i = 0; i < docs.length; i += BATCH) {
  const mutations = docs.slice(i, i + BATCH).map((d) => {
    const {_rev, ...doc} = d
    return {createOrReplace: doc}
  })
  const res = await post(mutateUrl, {mutations})
  if (res.status >= 300) fail(`mutate batch at ${i}`, res)
  console.log(`imported ${Math.min(i + BATCH, docs.length)}/${docs.length}`)
}

if (schemaFailure) {
  schemaFailure = await putSchemas()
  if (schemaFailure) fail('schemas', schemaFailure)
}

// The import is good only if every type counts the same as the export.
const types = Object.keys(source.byType).sort()
const q = `{${types.map((t) => `"${t}": count(*[_type == "${t}"])`).join(', ')}}`
const res = await request(groqUrl(`${base}/${API_VERSION}/data/query/${dataset}`, q), {headers: auth})
if (res.status !== 200) fail('count check', res)
const counts = JSON.parse(res.text).result
for (const t of types) {
  if (counts[t] !== source.byType[t]) {
    console.error(`count mismatch for ${t}: barkpark ${counts[t]}, export ${source.byType[t]}`)
    process.exit(1)
  }
}
console.log(`import verified: ${JSON.stringify(counts)}`)
