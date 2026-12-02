// Reads every published, non-system document of the public Sanity dataset in
// ONE anonymous query (no token exists in this job) and writes them to
// <out>/docs.json with <out>/source.json (count, per-type counts, sha256).
// The documents are not committed: they are fetched fresh on every run.
import fs from 'node:fs'
import path from 'node:path'
import {API_VERSION, groqUrl, request, canonical, sha256, need} from './lib.mjs'

const project = need('SANITY_PROJECT')
const dataset = need('SANITY_DATASET')
const out = process.argv[2] || 'work'
fs.mkdirSync(out, {recursive: true})

const endpoint = `https://${project}.api.sanity.io/${API_VERSION}/data/query/${dataset}`
const query = '*[!(_type match "sanity.*")] | order(_id asc)'
const res = await request(groqUrl(endpoint, query), {headers: {'user-agent': 'groq-bench'}})
if (res.status !== 200) {
  console.error(`export failed: HTTP ${res.status}: ${res.text.slice(0, 300)}`)
  process.exit(1)
}
const docs = JSON.parse(res.text).result
if (docs.some((d) => d._id.startsWith('drafts.'))) {
  console.error('export returned a draft: an anonymous read should see published documents only')
  process.exit(1)
}
const byType = {}
for (const d of docs) byType[d._type] = (byType[d._type] || 0) + 1
const source = {
  endpoint,
  query,
  fetchedAt: new Date().toISOString(),
  documents: docs.length,
  byType,
  sha256: sha256(docs.map((d) => canonical(d)).join('\n')),
}
fs.writeFileSync(path.join(out, 'docs.json'), JSON.stringify(docs))
fs.writeFileSync(path.join(out, 'source.json'), JSON.stringify(source, null, 2))
console.log(JSON.stringify(source))
