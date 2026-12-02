// Raw run file(s) -> summary.json, summary.md (README-ready table and
// footnote) and two SVG charts. Several raw files pool their samples.
//   node summarize.mjs --out <dir> raw-1.json [raw-2.json ...]
import fs from 'node:fs'
import path from 'node:path'
import {pct, round} from './lib.mjs'

const args = process.argv.slice(2)
const outAt = args.indexOf('--out')
const outDir = outAt >= 0 ? args.splice(outAt, 2)[1] : '.'
const runs = args.map((f) => JSON.parse(fs.readFileSync(f, 'utf8')))
if (!runs.length) {
  console.error('usage: summarize.mjs --out <dir> raw.json...')
  process.exit(2)
}
fs.mkdirSync(outDir, {recursive: true})

const TARGETS = ['barkpark', 'sanity-api', 'sanity-cdn']
const NAMES = {barkpark: 'Barkpark', 'sanity-api': 'Sanity API', 'sanity-cdn': 'Sanity API CDN'}

function stats(samples, key) {
  const v = samples.map((s) => s[key]).filter((x) => typeof x === 'number')
  return {n: v.length, p50: round(pct(v, 50), 1), p95: round(pct(v, 95), 1), max: round(pct(v, 100), 1)}
}

const byId = new Map()
for (const run of runs) {
  for (const q of run.queries) {
    const e = byId.get(q.id) || {id: q.id, label: q.label, query: q.query, params: q.params, samples: [], match: true, excluded: false, counts: q.counts, reasons: []}
    e.samples.push(...q.samples)
    if (!q.match) e.reasons.push('results differ')
    if (q.failedSamples) e.reasons.push(`${q.failedSamples} non-200 responses`)
    e.match = e.match && q.match
    e.excluded = e.excluded || q.excluded
    byId.set(q.id, e)
  }
}

const queries = [...byId.values()].map((q) => {
  const per = {}
  for (const t of TARGETS) {
    const warm = q.samples.filter((s) => s.target === t && s.phase === 'warm' && s.status === 200)
    const cold = q.samples.filter((s) => s.target === t && s.phase === 'cold' && s.status === 200)
    per[t] = {
      warm: stats(warm, 'totalMs'),
      cold: stats(cold, 'totalMs'),
      serverMs: stats(warm, 'serverMs'),
      bytes: pct(warm.map((s) => s.bytes), 50),
      wireBytes: pct(warm.map((s) => s.wireBytes), 50),
      coldConnectMs: round(pct(cold.map((s) => s.tlsMs ?? s.connectMs), 50), 1),
    }
  }
  return {id: q.id, label: q.label, query: q.query, params: q.params, counts: q.counts, match: q.match, excluded: q.excluded, reasons: [...new Set(q.reasons)], targets: per}
})

const included = queries.filter((q) => !q.excluded)
const excluded = queries.filter((q) => q.excluded)
const meta = runs.map((r) => r.meta)
const m0 = meta[0]

// Overall: pooled warm samples of the included queries.
function pooled(t, key, phase = 'warm') {
  const v = []
  for (const q of byId.values()) {
    if (q.excluded) continue
    for (const s of q.samples) if (s.target === t && s.phase === phase && s.status === 200 && typeof s[key] === 'number') v.push(s[key])
  }
  return {n: v.length, p50: round(pct(v, 50), 1), p95: round(pct(v, 95), 1), max: round(pct(v, 100), 1)}
}
const overall = Object.fromEntries(
  TARGETS.map((t) => [t, {warm: pooled(t, 'totalMs'), cold: pooled(t, 'totalMs', 'cold'), serverMs: pooled(t, 'serverMs')}]),
)

const summary = {generated: new Date().toISOString(), runs: meta, overall, queries}
fs.writeFileSync(path.join(outDir, 'summary.json'), JSON.stringify(summary, null, 2))

// ── Markdown ───────────────────────────────────────────────────────────────
const f = (s) => (s && s.p50 !== null ? `${s.p50} / ${s.p95}` : 'n/a')
const kb = (b) => (b === null || b === undefined ? 'n/a' : b < 1024 ? `${b} B` : `${(b / 1024).toFixed(1)} KB`)
const date = (m0.started || '').slice(0, 10)
const runsLine = meta.map((m) => `${(m.started || '').slice(0, 16).replace('T', ' ')} UTC, ${m.runner.region || 'region unknown'}`).join('; ')
const lines = []
lines.push('| Query | Rows | Server time, ms p50 / p95<br>Barkpark | Server time, ms p50 / p95<br>Sanity API | Round trip, ms p50 / p95<br>Barkpark ¹ | Round trip, ms p50 / p95<br>Sanity API | Round trip, ms p50 / p95<br>Sanity CDN | Response<br>Barkpark / Sanity |')
lines.push('|---|--:|--:|--:|--:|--:|--:|--:|')
for (const q of included) {
  const b = q.targets.barkpark
  const s = q.targets['sanity-api']
  const c = q.targets['sanity-cdn']
  lines.push(`| ${q.label} | ${q.counts?.barkpark ?? ''} | ${f(b.serverMs)} | ${f(s.serverMs)} | ${f(b.warm)} | ${f(s.warm)} | ${f(c.warm)} | ${kb(b.bytes)} / ${kb(s.bytes)} |`)
}
const o = overall
lines.push(`| **All ${included.length} queries** | | **${f(o.barkpark.serverMs)}** | **${f(o['sanity-api'].serverMs)}** | **${f(o.barkpark.warm)}** | **${f(o['sanity-api'].warm)}** | **${f(o['sanity-cdn'].warm)}** | |`)
lines.push('')
lines.push(
  `Cold (fresh connection, cache-busting parameter), round trip ms p50 / p95 over all included queries: Barkpark ${f(o.barkpark.cold)} ¹, Sanity API ${f(o['sanity-api'].cold)}, Sanity CDN ${f(o['sanity-cdn'].cold)}.`,
)
if (excluded.length) {
  lines.push('')
  lines.push(`Excluded (results not identical on both sides, or a request failed): ${excluded.map((q) => `${q.label} (${q.reasons.join(', ')})`).join('; ')}.`)
}
const shards = [...new Set([...byId.values()].flatMap((q) => q.samples.filter((x) => x.target === 'sanity-api' && x.shard).map((x) => x.shard)))]
const warmN = m0.method.warm
const coldN = m0.method.cold
const src = m0.source
lines.push('')
lines.push(
  `Measured from GitHub-hosted runners (${m0.runner.image || 'ubuntu'}), ${meta.length} run(s), samples pooled: ${runsLine}. ` +
    `Dataset: Sanity's public movies example (project \`${m0.sanity.project}\`, dataset \`${m0.sanity.dataset}\`), ` +
    `${src ? `${src.documents} published documents (${Object.entries(src.byType).map(([k, v]) => `${v} ${k}`).join(', ')}); ` : ''}` +
    `image asset documents left out. The same documents were imported into a fresh Barkpark dataset; every query is the same text on both sides, ` +
    `GET \`/${m0.method.apiVersion}/data/query\`, published perspective, and its result was checked equal (ignoring \`_rev\`, \`_createdAt\`, \`_updatedAt\`) before it was timed. ` +
    `Per run, query and target: ${warmN} warm requests on one keep-alive connection and ${coldN} cold ones${meta.length > 1 ? ` (pooled here: ${warmN * meta.length} warm and ${coldN * meta.length} cold)` : ''}, one request at a time, at least ${m0.method.gapMs} ms apart, round-robin across targets. ` +
    `Server time is the \`ms\` each API reports in its response body (whole milliseconds). ` +
    `Sanity: anonymous reads${shards.length ? ` (answered by \`${shards.join('`, `')}\`)` : ''} of \`${m0.targets[1].endpoint}\` (live API) and \`${m0.targets[2].endpoint}\` (CDN, which may answer warm requests from cache). ` +
    `Barkpark: version ${m0.barkpark.version}, built on the runner from ${[...new Set(meta.map((m) => `\`${(m.barkpark.commit || '').slice(0, 9)}\``))].join(', ')}` +
    `${meta.some((m) => m.barkpark.apiTree) ? ` (server tree \`api/\` = \`${meta.find((m) => m.barkpark.apiTree).barkpark.apiTree.slice(0, 9)}\`)` : ''}, self-host compose stack with Postgres, admin token, read limit lifted.`,
)
lines.push('')
lines.push(
  '¹ Barkpark ran on the same runner as the client, so its round trip has no network in it; Sanity\'s does (runner to the Sanity region that answered, and back). ' +
    'Compare round trips within one service, and compare the two services on server time. With about 200 documents both engines answer in a few milliseconds; a larger dataset can rank them differently.',
)
fs.writeFileSync(path.join(outDir, 'summary.md'), lines.join('\n') + '\n')

// ── Charts ─────────────────────────────────────────────────────────────────
// Static SVG for a README: ink for Barkpark, greys for Sanity, no brand colour.
// Colours are tokens with a dark-mode override; text never takes a series colour.
const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

function chart({title, subtitle, series, rows, unit, file}) {
  const W = 760
  const left = 190
  const right = 24
  const barH = 10
  const gap = 2
  const groupGap = 14
  const top = 78
  const groupH = series.length * barH + (series.length - 1) * gap
  const H = top + rows.length * (groupH + groupGap) + 46
  // One outlier would flatten every other bar, so the axis may stop short of
  // it: a bar past the axis is cut with a break mark and keeps its value label.
  const tops = rows.flatMap((r) => series.map((s) => r.values[s.key]?.p50 ?? 0)).sort((a, b) => b - a)
  const below = tops.find((t) => t <= tops[0] / 3)
  const clip = below !== undefined && below > 0 && tops.indexOf(below) <= 2
  const max = Math.max(1, clip ? below * 1.15 : tops[0])
  const step = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000].find((s) => max / s <= 6) || 1000
  const axisMax = Math.ceil(max / step) * step
  const plotW = W - left - right - 80
  const x = (v) => left + (plotW * Math.min(v, axisMax)) / axisMax
  const cut = (v) => v > axisMax
  const o = []
  o.push(`<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" role="img" aria-labelledby="t d">`)
  o.push(`<title id="t">${esc(title)}</title><desc id="d">${esc(subtitle)}. ${esc(rows.map((r) => `${r.label}: ${series.map((s) => `${s.name} ${r.values[s.key]?.p50 ?? 'n/a'} ${unit}`).join(', ')}`).join('; '))}</desc>`)
  o.push(`<style>
  svg{--bg:#ffffff;--ink:#1a1a1a;--ink2:#5c5c5c;--muted:#8a8a8a;--grid:#e6e6e6;--s0:#1a1a1a;--s1:#8c8c8c;--s2:#c4c4c4;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif}
  @media (prefers-color-scheme: dark){svg{--bg:#0d1117;--ink:#f0f0f0;--ink2:#b0b0b0;--muted:#8a8a8a;--grid:#2a2f36;--s0:#f0f0f0;--s1:#8f8f8f;--s2:#525252}}
  .bg{fill:var(--bg)}.t{fill:var(--ink);font-size:15px;font-weight:600}.st{fill:var(--ink2);font-size:12px}
  .lab{fill:var(--ink);font-size:12px}.tick{fill:var(--muted);font-size:11px}.val{fill:var(--ink2);font-size:10.5px}
  .grid{stroke:var(--grid);stroke-width:1}.brk{stroke:var(--bg);stroke-width:2.5}
  .s0{fill:var(--s0)}.s1{fill:var(--s1)}.s2{fill:var(--s2)}
</style>`)
  o.push(`<rect class="bg" width="${W}" height="${H}" rx="6"/>`)
  o.push(`<text class="t" x="16" y="26">${esc(title)}</text>`)
  o.push(`<text class="st" x="16" y="45">${esc(subtitle)}</text>`)
  // legend
  let lx = left
  for (const [i, s] of series.entries()) {
    o.push(`<rect class="s${i}" x="${lx}" y="56" width="10" height="10" rx="2"/><text class="lab" x="${lx + 15}" y="65">${esc(s.name)}</text>`)
    lx += 22 + s.name.length * 7
  }
  o.push(`<text class="tick" x="${W - right}" y="65" text-anchor="end">median (p50); p95 in the table</text>`)
  const plotBottom = H - 40
  for (let v = 0; v <= axisMax; v += step) {
    o.push(`<line class="grid" x1="${x(v)}" x2="${x(v)}" y1="${top - 4}" y2="${plotBottom}"/>`)
    o.push(`<text class="tick" x="${x(v)}" y="${plotBottom + 16}" text-anchor="middle">${v}</text>`)
  }
  o.push(`<text class="tick" x="${W - right}" y="${plotBottom + 32}" text-anchor="end">${esc(unit)}</text>`)
  rows.forEach((r, gi) => {
    const gy = top + gi * (groupH + groupGap)
    o.push(`<text class="lab" x="${left - 10}" y="${gy + groupH / 2 + 4}" text-anchor="end">${esc(r.label)}</text>`)
    series.forEach((s, si) => {
      const v = r.values[s.key]
      if (!v || v.p50 === null) return
      const y = gy + si * (barH + gap)
      const w = Math.max(4, x(v.p50) - left)
      o.push(`<path class="s${si}" d="M${left},${y}h${w - 3}a3,3 0 0 1 3,3v${barH - 6}a3,3 0 0 1 -3,3h${-(w - 3)}z"><title>${esc(`${r.label}, ${s.name}: p50 ${v.p50} ${unit}, p95 ${v.p95} ${unit}`)}</title></path>`)
      if (cut(v.p50)) {
        const bx = x(axisMax) - 14
        o.push(`<path class="brk" d="M${bx},${y + barH + 1}l4,${-barH - 2}M${bx + 5},${y + barH + 1}l4,${-barH - 2}"/>`)
      }
      o.push(`<text class="val" x="${x(v.p50) + 5}" y="${y + barH - 1}">${v.p50}</text>`)
    })
  })
  o.push('</svg>')
  fs.writeFileSync(path.join(outDir, file), o.join('\n') + '\n')
}

chart({
  title: 'GROQ server time, Barkpark vs Sanity',
  subtitle: `The "ms" each API reports, warm requests, same queries and documents (${date})`,
  series: [
    {key: 'barkpark', name: 'Barkpark'},
    {key: 'sanity-api', name: 'Sanity API'},
  ],
  rows: included.map((q) => ({label: q.label, values: {barkpark: q.targets.barkpark.serverMs, 'sanity-api': q.targets['sanity-api'].serverMs}})),
  unit: 'ms',
  file: 'server-time.svg',
})
chart({
  title: 'GROQ round trip from a GitHub runner',
  subtitle: `Warm requests. Barkpark on the same runner (no network); Sanity over the internet (${date})`,
  series: [
    {key: 'barkpark', name: 'Barkpark (local)'},
    {key: 'sanity-api', name: 'Sanity API'},
    {key: 'sanity-cdn', name: 'Sanity API CDN'},
  ],
  rows: included.map((q) => ({label: q.label, values: {barkpark: q.targets.barkpark.warm, 'sanity-api': q.targets['sanity-api'].warm, 'sanity-cdn': q.targets['sanity-cdn'].warm}})),
  unit: 'ms',
  file: 'round-trip.svg',
})
console.log(lines.join('\n'))
