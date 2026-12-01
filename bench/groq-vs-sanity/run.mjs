// The measurement. For each query and each of three targets (Barkpark, Sanity
// API, Sanity API CDN), one request at a time, round-robin across targets so a
// network blip hits all three alike:
//   cold  COLD samples: a fresh TCP+TLS connection and a unique, unused
//         `$benchNonce` parameter, so a CDN cannot answer from cache;
//   prime one untimed request on a keep-alive connection; its result is the
//         one the equality check compares;
//   warm  WARM samples: the same URL again on that connection (the CDN may
//         answer from cache here, and that is what it is for).
// Every Sanity request is anonymous and at least GAP_MS after the previous one.
// Writes one raw JSON file: every sample, plus the run's metadata.
import fs from 'node:fs'
import http from 'node:http'
import https from 'node:https'
import os from 'node:os'
import {API_VERSION, groqUrl, request, sameResult, resultCount, sleep, need} from './lib.mjs'
import {QUERIES, IGNORED_KEYS as IGNORED} from './queries.mjs'

const WARM = Number(process.env.WARM || 30)
const COLD = Number(process.env.COLD || 3)
const GAP_MS = Number(process.env.GAP_MS || 250)
const out = process.argv[2] || 'raw.json'

const project = need('SANITY_PROJECT')
const sanityDataset = need('SANITY_DATASET')
const bpBase = need('BP_BASE')
const bpDataset = need('BP_DATASET')
const bpToken = process.env.BP_TOKEN || ''

const TARGETS = [
  {
    id: 'barkpark',
    endpoint: `${bpBase}/${API_VERSION}/data/query/${bpDataset}`,
    headers: bpToken ? {authorization: `Bearer ${bpToken}`} : {},
  },
  {id: 'sanity-api', endpoint: `https://${project}.api.sanity.io/${API_VERSION}/data/query/${sanityDataset}`, headers: {}},
  {id: 'sanity-cdn', endpoint: `https://${project}.apicdn.sanity.io/${API_VERSION}/data/query/${sanityDataset}`, headers: {}},
]
for (const t of TARGETS) t.headers['user-agent'] = 'groq-bench'

const keepAlive = (endpoint) =>
  endpoint.startsWith('https:') ? new https.Agent({keepAlive: true, maxSockets: 1}) : new http.Agent({keepAlive: true, maxSockets: 1})

let lastSent = 0
async function send(target, url, agent) {
  const wait = lastSent + GAP_MS - Date.now()
  if (wait > 0) await sleep(wait)
  lastSent = Date.now()
  return request(url, {headers: target.headers, agent})
}

function sample(target, phase, i, res) {
  let serverMs = null
  let count = null
  try {
    const body = JSON.parse(res.text)
    serverMs = typeof body.ms === 'number' ? body.ms : null
    count = resultCount(body.result)
  } catch {}
  const h = res.headers
  return {
    target: target.id,
    phase,
    i,
    status: res.status,
    totalMs: res.totalMs,
    ttfbMs: res.ttfbMs,
    connectMs: res.connectMs,
    tlsMs: res.tlsMs,
    bytes: res.bytes,
    wireBytes: res.wireBytes,
    encoding: h['content-encoding'] || null,
    serverMs,
    serverTiming: h['server-timing'] || null,
    cacheAge: h['x-sanity-age'] ?? h['age'] ?? null,
    shard: h['x-sanity-shard'] || null,
    resultCount: count,
  }
}

// Does each target accept an unused parameter? Sanity does; if Barkpark did
// not, its cold samples would go without the nonce (it has no response cache).
async function nonceOk(target) {
  const res = await send(target, groqUrl(target.endpoint, 'count(*[_type == "movie"])', {benchNonce: 'probe'}))
  return res.status === 200
}

async function regionOfRunner() {
  // GitHub-hosted runners are Azure VMs; the instance metadata service names
  // the region. Absent elsewhere: recorded as null.
  try {
    const res = await request('http://169.254.169.254/metadata/instance/compute/location?api-version=2021-02-01&format=text', {
      headers: {Metadata: 'true'},
      timeoutMs: 2000,
    })
    return res.status === 200 ? res.text.trim() : null
  } catch {
    return null
  }
}

const started = new Date().toISOString()
for (const t of TARGETS) t.nonce = await nonceOk(t)

const results = []
let n = 0
for (const q of QUERIES) {
  const samples = []
  // cold
  for (let i = 0; i < COLD; i++) {
    for (const t of TARGETS) {
      const params = t.nonce ? {...q.params, benchNonce: `${Date.now()}-${n++}`} : q.params
      const res = await send(t, groqUrl(t.endpoint, q.query, params), false)
      samples.push(sample(t, 'cold', i, res))
    }
  }
  // prime + warm
  const agents = Object.fromEntries(TARGETS.map((t) => [t.id, keepAlive(t.endpoint)]))
  const primed = {}
  for (const t of TARGETS) {
    const res = await send(t, groqUrl(t.endpoint, q.query, q.params), agents[t.id])
    let body = null
    try {
      body = JSON.parse(res.text)
    } catch {}
    primed[t.id] = {status: res.status, body, error: res.status === 200 ? null : res.text.slice(0, 400)}
  }
  for (let i = 0; i < WARM; i++) {
    for (const t of TARGETS) {
      const res = await send(t, groqUrl(t.endpoint, q.query, q.params), agents[t.id])
      samples.push(sample(t, 'warm', i, res))
    }
  }
  for (const a of Object.values(agents)) a.destroy()

  const ok = (id) => primed[id].status === 200 && primed[id].body
  const counts = Object.fromEntries(TARGETS.map((t) => [t.id, ok(t.id) ? resultCount(primed[t.id].body.result) : null]))
  const cmp = (a, b) => ok(a) && ok(b) && sameResult(primed[a].body.result, primed[b].body.result, {ordered: q.ordered !== false, ignored: IGNORED})
  const match = cmp('barkpark', 'sanity-api')
  const failed = samples.filter((s) => s.status !== 200).length
  const entry = {
    id: q.id,
    label: q.label,
    query: q.query,
    params: q.params || {},
    ordered: q.ordered !== false,
    counts,
    match,
    cdnMatchesApi: cmp('sanity-cdn', 'sanity-api'),
    failedSamples: failed,
    excluded: !match || failed > 0,
    errors: Object.fromEntries(TARGETS.filter((t) => primed[t.id].error).map((t) => [t.id, primed[t.id].error])),
    samples,
  }
  // On a mismatch keep both results, so the difference can be read later.
  if (!match) entry.mismatch = {barkpark: primed.barkpark.body?.result ?? null, sanityApi: primed['sanity-api'].body?.result ?? null}
  results.push(entry)
  console.log(`${q.id}: match=${match} counts=${JSON.stringify(counts)} failed=${failed}`)
}

const meta = {
  started,
  finished: new Date().toISOString(),
  runner: {
    region: await regionOfRunner(),
    os: `${os.type()} ${os.release()}`,
    image: process.env.ImageOS || null,
    imageVersion: process.env.ImageVersion || null,
    cpus: os.cpus().length,
    node: process.version,
    githubRunId: process.env.GITHUB_RUN_ID || null,
  },
  method: {warm: WARM, cold: COLD, gapMs: GAP_MS, concurrency: 1, apiVersion: API_VERSION, ignoredKeys: IGNORED},
  targets: TARGETS.map((t) => ({id: t.id, endpoint: t.endpoint, nonce: t.nonce, auth: Boolean(t.headers.authorization)})),
  barkpark: {
    commit: process.env.BP_COMMIT || null,
    apiTree: process.env.BP_API_TREE || null,
    version: process.env.BP_VERSION || null,
    where: process.env.BP_WHERE || null,
    dataset: bpDataset,
  },
  sanity: {project, dataset: sanityDataset},
  source: process.env.SOURCE_JSON ? JSON.parse(fs.readFileSync(process.env.SOURCE_JSON, 'utf8')) : null,
  sanityRequests: results.reduce((a, r) => a + r.samples.filter((s) => s.target !== 'barkpark').length, 0) + results.length * 2 + 2,
}
fs.writeFileSync(out, JSON.stringify({meta, queries: results}, null, 1))
console.log(`wrote ${out}`)
