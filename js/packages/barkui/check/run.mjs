// node check/run.mjs: the showroom check over parts/. Exits non-zero when a part
// folder is incomplete, a press step fails, a light stays off, the page logs an
// error or asks the network, anything runs past its time limit, or the whole run
// passes its ceiling (check/capacity.mjs, check/ceiling.mjs). A folder of more parts
// than one job holds is checked as CI checks it: each group of the split in turn, each
// group's proof in dist/proofs, joined into dist/proof.json (check/merge.mjs), and the
// page built from the joined proof, so it shows every part's lights.
//
// node check/run.mjs --group k --parts a,b --report file: one CI job of the check
// (check/jobs.mjs). It splits the folder again, refuses unless its group k is the
// list the plan handed it, and reads those parts on the full showroom with the other stages hidden except for each
// part's follower. Its proof goes to dist/proofs/group-k.json, and its report gives the closing check the group,
// parts, commit, whether it passed and that proof, which the closing check joins with the other groups'.
import { wallLine } from './wall.mjs'
import { rmSync, writeFileSync } from 'node:fs'
import { parseArgs } from 'node:util'
import { buildShowroom, proofPath } from '../build/showroom.mjs'
import { capacitySentence, ceilingFor, PER_JOB } from './capacity.mjs'
import { captureSentence } from './capture.mjs'
import { enforceCeiling } from './ceiling.mjs'
import { runCheck } from './check.mjs'
import { folderNames, legGroup, materialize, partsDir, split } from './jobs.mjs'
import { holderSentence } from './layers.mjs'
import { groupProofFile, mergeProofs, proofsDir, readProofs, unlit, writeProof } from './merge.mjs'

const { values: args } = parseArgs({ options: { group: { type: 'string' }, parts: { type: 'string' }, report: { type: 'string' } } })
let group = null
let dir
try {
  if (args.group !== undefined) {
    if (!/^[1-9]\d*$/.test(args.group)) throw new Error(`jobs: --group takes a group number, not ${JSON.stringify(args.group)}`)
    group = legGroup(Number(args.group), args.parts ?? '')
  }
  dir = materialize()
} catch (e) {
  console.log(`check: ${e.message}`)
  process.exit(1)
}
const names = group ? group.parts : null
const all = folderNames(dir)
const parts = names ? names.length : all.length
enforceCeiling(
  ceilingFor(parts),
  (s) => `check: FAIL the run passed its ceiling of ${s} s for ${parts} part(s). ${capacitySentence()} Read the run again on CI's runner and put the reading in check/capacity.mjs, or split the check.`,
)
let ok
if (group) {
  console.log(`check: group ${group.group} of ${group.of}: ${names.join(', ')}${dir === partsDir ? '' : ` (from ${dir})`}`)
  const run = await runCheck({ dir, names, proofFile: groupProofFile(group.group) })
  ok = run.ok
  if (args.report) writeFileSync(args.report, JSON.stringify({ group: group.group, of: group.of, parts: names, sha: process.env.GITHUB_SHA ?? '', ok, proof: run.proof }) + '\n')
} else if (all.length <= PER_JOB) {
  ;({ ok } = await runCheck({ dir }))
} else {
  // More parts than one job holds: every group in turn, as CI runs them side by side, then one proof of them all.
  rmSync(proofsDir, { recursive: true, force: true })
  const groups = split(all)
  ok = true
  for (const g of groups) {
    console.log(`check: group ${g.group} of ${g.of}: ${g.parts.join(', ')}`)
    const run = await runCheck({ dir, names: g.parts, proofFile: groupProofFile(g.group) })
    ok &&= run.ok
  }
  const { proof, rows } = mergeProofs(readProofs(proofsDir))
  for (const r of rows) console.log(`check: ${r}`)
  if (!proof) ok = false
  else {
    writeProof(proofPath, proof)
    const dark = unlit(proof, all)
    for (const r of dark) console.log(`check: ${r}`)
    if (dark.length) ok = false
    await buildShowroom({ dir, proof: proofPath, quiet: true })
    console.log(`check: one proof of ${Object.keys(proof.parts).length} part(s) from ${groups.length} group(s); ${dark.length ? `${dark.length} reason(s) a light is off` : 'every light on'}`)
  }
}
console.log(holderSentence())
console.log(captureSentence())
console.log(wallLine())
process.exit(ok ? 0 : 1)
