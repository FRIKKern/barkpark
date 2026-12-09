// One proof for every part. A check job proves at most PER_JOB parts (check/capacity.mjs), so no one run lights the
// whole showroom: CI checks the parts in groups (check/jobs.mjs), each group writing its own proof. Here the groups'
// proofs are joined into one proof.json, so one page shows every part's lights. The closing check (check/jobs.mjs,
// closeRun) joins them from the groups' reports and is red unless every part folder was proved by exactly one group,
// every group proved the same full showroom, and every part has every light on; a run of every group on one machine
// (node check/run.mjs) joins them the same way. Node only: the closing check installs nothing.
//
// node check/merge.mjs --reports <dir> --out <file>: the same join over a run's barkui-report-* artifacts, downloaded
// into one folder (each group's report carries its proof). Warns about report commits that differ from HEAD.
// Prints its rows and exits 1 unless green.
// node check/merge.mjs --proofs <dir> --out <file>: joins whatever group proofs a machine holds (dist/proofs, which
// `node check/run.mjs --group k` writes); a part no group proved stays dark on the page. Exits 1 on a conflict.
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { parseArgs } from 'node:util'
import { pathToFileURL } from 'node:url'
import { LIGHTS } from './lights.mjs'
// check/jobs.mjs imports this module too, for the closing check; neither reads the other's bindings as it loads.
import { partNames, readReports } from './jobs.mjs'

export const proofsDir = join(import.meta.dirname, '..', 'dist', 'proofs')
export const groupProofFile = (k, dir = proofsDir) => join(dir, `group-${k}.json`)

const isProof = (p) => !!p && typeof p === 'object' && typeof p.foundation === 'string' && !!p.foundation && !!p.parts && typeof p.parts === 'object' && !Array.isArray(p.parts)

/** Joins proofs ([{ from, proof }]) into one. `rows` names every conflict in plain words, and a conflict leaves no
    proof: proofs of different showrooms, or a part two of them proved, are never joined. */
export function mergeProofs(list) {
  const rows = []
  if (!list.length) return { proof: null, rows: ['no proof to join'] }
  for (const { from, proof } of list) if (!isProof(proof)) rows.push(`${from} is not a check proof`)
  if (rows.length) return { proof: null, rows }
  const [first] = list
  for (const { from, proof } of list.slice(1))
    if (proof.foundation !== first.proof.foundation) rows.push(`${from} proved another showroom (foundation ${proof.foundation}) than ${first.from} (${first.proof.foundation}); proofs of different showrooms are never joined`)
  const by = new Map()
  for (const { from, proof } of list)
    for (const n of Object.keys(proof.parts)) {
      if (by.has(n)) rows.push(`parts/${n}: proved by both ${by.get(n)} and ${from}`)
      else by.set(n, from)
    }
  if (rows.length) return { proof: null, rows }
  const names = [...by.keys()].sort()
  const all = (k) => [...new Set(list.map((x) => x.proof[k]).filter(Boolean))]
  const proof = {
    ranAt: all('ranAt').sort().at(-1) ?? '',
    browser: all('browser').join(' and '),
    uiSdk: first.proof.uiSdk,
    foundation: first.proof.foundation,
    parts: Object.fromEntries(names.map((n) => [n, list.find((x) => x.from === by.get(n)).proof.parts[n]])),
    errors: list.flatMap(({ from, proof }) => (proof.errors ?? []).map((error) => `${from}: ${error}`)),
    runs: list.map(({ from, proof: p }) => ({ from, ranAt: p.ranAt ?? '', parts: Object.keys(p.parts) })),
  }
  return { proof, rows }
}

/** What keeps a joined proof from showing every part folder with every light on, in plain words; empty when none. */
export function unlit(proof, names) {
  const rows = []
  for (const e of proof.errors ?? []) rows.push(`a check run logged an error, which turns every light off: ${e}`)
  for (const n of names) {
    const run = proof.parts[n]
    if (!run) {
      rows.push(`parts/${n}: no group proved it`)
      continue
    }
    if (run.failed) rows.push(`parts/${n}: its run failed: ${run.failed}`)
    for (const [key, label] of LIGHTS) {
      const l = run.lights?.[key]
      if (l?.pass !== true) rows.push(`parts/${n}: "${label}" is off: ${l?.detail ?? 'not in the proof'}`)
    }
  }
  for (const n of Object.keys(proof.parts)) if (!names.includes(n)) rows.push(`parts/${n} is in the proof, but this checkout has no such part folder`)
  return rows
}

/** The closing check's join: every group report's proof, which must prove exactly the parts its report names. */
export function joinReports(reports, names) {
  const rows = []
  const groups = reports.filter((r) => !r.file.startsWith('selftest-'))
  for (const r of groups) if (r.error) rows.push(`report ${r.file} cannot be read (${r.error})`)
  const read = groups.filter((r) => !r.error)
  for (const r of read) {
    if (!isProof(r.data?.proof)) rows.push(`report ${r.file} carries no proof`)
    else {
      const proved = Object.keys(r.data.proof.parts).sort().join(',')
      const named = [...(r.data.parts ?? [])].sort().join(',')
      if (proved !== named) rows.push(`report ${r.file} names ${named || 'no part'}, but its proof proved ${proved || 'none'}`)
    }
  }
  if (rows.length) return { proof: null, rows }
  const joined = mergeProofs(read.map((r) => ({ from: r.file, proof: r.data.proof })))
  if (!joined.proof) return joined
  return { proof: joined.proof, rows: unlit(joined.proof, names) }
}

/** Every group proof in a folder, by file name. */
export function readProofs(dir) {
  if (!existsSync(dir)) return []
  return readdirSync(dir)
    .filter((f) => /^group-\d+\.json$/.test(f))
    .sort((a, b) => parseInt(a.slice(6), 10) - parseInt(b.slice(6), 10))
    .map((from) => ({ from, proof: JSON.parse(readFileSync(join(dir, from), 'utf8')) }))
}

export function writeProof(file, proof) {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, JSON.stringify(proof, null, 2) + '\n')
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values: a } = parseArgs({ options: { reports: { type: 'string' }, proofs: { type: 'string' }, out: { type: 'string' } } })
  try {
    if (!a.out || !!a.reports === !!a.proofs) throw new Error('use --reports <dir> --out <file>, or --proofs <dir> --out <file>')
    const names = partNames()
    if (a.reports) {
      const reports = readReports(a.reports)
      try {
        const head = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: import.meta.dirname, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim()
        for (const { file, data, error } of reports) {
          if (!error && data?.sha !== head)
            console.warn(`merge: warning: report ${file} records ${data?.sha || 'no commit'}. HEAD is ${head}.`)
        }
      } catch {
        console.warn('merge: warning: could not read HEAD to compare report commits')
      }
      const { proof, rows } = joinReports(reports, names)
      for (const r of rows) console.log(`RED ${r}`)
      if (!proof || rows.length) process.exit(1)
      writeProof(a.out, proof)
      console.log(`green: one proof of ${names.length} part(s) from ${proof.runs.length} group(s), each part with all ${LIGHTS.length} lights on, written to ${a.out}`)
    } else {
      const { proof, rows } = mergeProofs(readProofs(a.proofs))
      for (const r of rows) console.log(`merge: ${r}`)
      if (!proof) process.exit(1)
      writeProof(a.out, proof)
      const dark = unlit(proof, names)
      for (const r of dark) console.log(`  ${r}`)
      console.log(`merge: ${Object.keys(proof.parts).length} of ${names.length} part(s) from ${proof.runs.length} proof(s) written to ${a.out}; ${dark.length ? `${dark.length} reason(s) a light is off` : 'every light on'}`)
    }
  } catch (e) {
    console.error(`merge: ${e.message}`)
    process.exit(1)
  }
}
