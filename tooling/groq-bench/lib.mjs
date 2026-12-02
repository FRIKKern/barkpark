// Shared HTTP and statistics helpers. Node built-ins only, so the bench needs
// no install step and no lockfile.
import http from 'node:http'
import https from 'node:https'
import zlib from 'node:zlib'
import crypto from 'node:crypto'

export const API_VERSION = 'v2025-02-19'

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

// One request, timed with a monotonic clock. `agent: false` opens a fresh
// TCP (and TLS) connection; a keep-alive agent reuses one. Timings:
// connectMs/tlsMs (fresh connections only), ttfbMs (first response byte),
// totalMs (last body byte, before decompression).
export function request(url, {method = 'GET', headers = {}, body, agent, timeoutMs = 30000} = {}) {
  const u = new URL(url)
  const mod = u.protocol === 'https:' ? https : http
  return new Promise((resolve, reject) => {
    const t0 = process.hrtime.bigint()
    const ms = () => Number(process.hrtime.bigint() - t0) / 1e6
    let connectMs = null
    let tlsMs = null
    let ttfbMs = null
    const req = mod.request(
      u,
      {method, headers: {'accept-encoding': 'gzip', ...headers}, agent, timeout: timeoutMs},
      (res) => {
        const chunks = []
        res.once('data', () => {
          ttfbMs = ms()
        })
        res.on('data', (c) => chunks.push(c))
        res.on('end', () => {
          const totalMs = ms()
          const wire = Buffer.concat(chunks)
          let decoded = wire
          if (res.headers['content-encoding'] === 'gzip') decoded = zlib.gunzipSync(wire)
          else if (res.headers['content-encoding'] === 'br') decoded = zlib.brotliDecompressSync(wire)
          resolve({
            status: res.statusCode,
            headers: res.headers,
            text: decoded.toString('utf8'),
            wireBytes: wire.length,
            bytes: decoded.length,
            connectMs,
            tlsMs,
            ttfbMs: ttfbMs ?? totalMs,
            totalMs,
          })
        })
        res.on('error', reject)
      },
    )
    req.on('socket', (s) => {
      if (s.connecting) {
        s.once('connect', () => {
          connectMs = ms()
        })
        s.once('secureConnect', () => {
          tlsMs = ms()
        })
      }
    })
    req.on('timeout', () => req.destroy(new Error(`timeout after ${timeoutMs} ms: ${u.host}`)))
    req.on('error', reject)
    if (body) req.write(body)
    req.end()
  })
}

export function groqUrl(endpoint, query, params = {}) {
  const u = new URL(endpoint)
  u.searchParams.set('query', query)
  for (const [k, v] of Object.entries(params)) u.searchParams.set(`$${k}`, JSON.stringify(v))
  return u.toString()
}

// Canonical JSON: object keys sorted, ignored keys dropped at every depth.
export function canonical(value, ignored = []) {
  const drop = new Set(ignored)
  const walk = (v) => {
    if (Array.isArray(v)) return v.map(walk)
    if (v && typeof v === 'object') {
      const out = {}
      for (const k of Object.keys(v).sort()) if (!drop.has(k)) out[k] = walk(v[k])
      return out
    }
    return v
  }
  return JSON.stringify(walk(value))
}

// Equal as written, or (unordered) equal as a multiset of top-level items.
export function sameResult(a, b, {ordered = true, ignored = []} = {}) {
  if (!ordered && Array.isArray(a) && Array.isArray(b)) {
    const ca = a.map((x) => canonical(x, ignored)).sort()
    const cb = b.map((x) => canonical(x, ignored)).sort()
    return JSON.stringify(ca) === JSON.stringify(cb)
  }
  return canonical(a, ignored) === canonical(b, ignored)
}

export function resultCount(r) {
  if (Array.isArray(r)) return r.length
  if (r === null || r === undefined) return 0
  return 1
}

// Nearest-rank percentile over a numeric list.
export function pct(values, p) {
  const v = values.filter((x) => Number.isFinite(x)).sort((a, b) => a - b)
  if (!v.length) return null
  const rank = Math.max(1, Math.ceil((p / 100) * v.length))
  return v[rank - 1]
}

export const round = (x, d = 1) => (x === null || x === undefined ? null : Number(x.toFixed(d)))

export const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex')

export function need(name) {
  const v = process.env[name]
  if (!v) {
    console.error(`missing env ${name}`)
    process.exit(2)
  }
  return v
}
