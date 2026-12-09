// The groups' proofs joined into one (check/merge.mjs): what the closing check is red for, each planted here, and
// the page that shows a joined proof.
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterAll, describe, expect, it } from 'vitest'
import { LIGHTS, renderPage } from '../build/page.mjs'
import { closeRun, JOBS, partNames, SELFTEST_JOBS, split } from '../check/jobs.mjs'
import { joinReports, mergeProofs, readProofs, unlit } from '../check/merge.mjs'
import { reportFile, selftestReport } from '../check/selftest-report.mjs'

const scratch = mkdtempSync(join(tmpdir(), 'barkui-merge-test-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const allOn = () => Object.fromEntries(LIGHTS.map(([k]) => [k, { pass: true, detail: 'proved' }]))
const run = (hash) => ({ hash, lights: allOn() })
const proofOf = (names, over = {}) => ({ ranAt: '2026-12-09T10:00:00.000Z', browser: 'Chromium 1', uiSdk: '0', foundation: 'F', parts: Object.fromEntries(names.map((n) => [n, run(`h-${n}`)])), errors: [], ...over })
const reportOf = (group, names, over = {}) => ({ file: `group-${group}.json`, data: { group, of: 2, parts: names, sha: 'abc', ok: true, proof: proofOf(names), ...over } })
const NAMES = ['a', 'b', 'c', 'd']
const good = () => [reportOf(1, ['a', 'c']), reportOf(2, ['b', 'd'])]

describe('mergeProofs joins proofs of one showroom, and only those', () => {
  it('joins two groups into one proof of every part, with the latest time and the runs it came from', () => {
    const { proof, rows } = mergeProofs([
      { from: 'group-1.json', proof: proofOf(['a', 'c']) },
      { from: 'group-2.json', proof: proofOf(['b', 'd'], { ranAt: '2026-12-09T11:00:00.000Z' }) },
    ])
    expect(rows).toEqual([])
    expect(Object.keys(proof.parts)).toEqual(NAMES)
    expect(proof.parts.b).toEqual(run('h-b'))
    expect(proof.ranAt).toBe('2026-12-09T11:00:00.000Z')
    expect(proof.foundation).toBe('F')
    expect(proof.runs).toEqual([
      { from: 'group-1.json', ranAt: '2026-12-09T10:00:00.000Z', parts: ['a', 'c'] },
      { from: 'group-2.json', ranAt: '2026-12-09T11:00:00.000Z', parts: ['b', 'd'] },
    ])
    expect(unlit(proof, NAMES)).toEqual([])
  })

  it('refuses nothing to join, a file that is no proof, two showrooms and a part proved twice, each by name', () => {
    expect(mergeProofs([])).toEqual({ proof: null, rows: ['no proof to join'] })
    expect(mergeProofs([{ from: 'x.json', proof: { parts: {} } }]).rows).toEqual(['x.json is not a check proof'])
    const two = mergeProofs([{ from: 'group-1.json', proof: proofOf(['a']) }, { from: 'group-2.json', proof: proofOf(['b'], { foundation: 'G' }) }])
    expect(two.proof).toBeNull()
    expect(two.rows).toEqual(['group-2.json proved another showroom (foundation G) than group-1.json (F); proofs of different showrooms are never joined'])
    const twice = mergeProofs([{ from: 'group-1.json', proof: proofOf(['a', 'b']) }, { from: 'group-2.json', proof: proofOf(['b']) }])
    expect(twice.proof).toBeNull()
    expect(twice.rows).toEqual(['parts/b: proved by both group-1.json and group-2.json'])
  })
})

describe('unlit names whatever keeps a part dark', () => {
  const joined = (edit) => {
    const p = mergeProofs([{ from: 'group-1.json', proof: proofOf(['a', 'c']) }, { from: 'group-2.json', proof: proofOf(['b', 'd']) }]).proof
    edit(p)
    return unlit(p, NAMES)
  }
  it('is red for each light off, by part and light, and for a part with a light missing from its proof', () => {
    for (const [key, label] of LIGHTS) {
      expect(joined((p) => (p.parts.c.lights[key] = { pass: false, detail: 'planted' })), key).toEqual([`parts/c: "${label}" is off: planted`])
      expect(joined((p) => delete p.parts.d.lights[key]), key).toEqual([`parts/d: "${label}" is off: not in the proof`])
    }
  })
  it('is red for a part no group proved, a failed run, a page error and a part that is no folder', () => {
    expect(joined((p) => delete p.parts.b)).toEqual(['parts/b: no group proved it'])
    expect(joined((p) => (p.parts.a.failed = 'a step timed out'))).toEqual(['parts/a: its run failed: a step timed out'])
    expect(joined((p) => p.errors.push('console: boom'))).toEqual(['a check run logged an error, which turns every light off: console: boom'])
    expect(joined((p) => (p.parts.z = run('h-z')))).toEqual(['parts/z is in the proof, but this checkout has no such part folder'])
  })
})

describe("the closing check's join, from the groups' reports", () => {
  it('is green with a proof in every group report, and reads no selftest report', () => {
    const selftest = { file: reportFile('views'), data: { key: 'views' } }
    const { proof, rows } = joinReports([...good(), selftest], NAMES)
    expect(rows).toEqual([])
    expect(Object.keys(proof.parts)).toEqual(NAMES)
  })
  it('is red for no report, an unreadable one, one with no proof, or one whose proof proved other parts than it names', () => {
    expect(joinReports([], NAMES).rows).toEqual(['no proof to join'])
    expect(joinReports([...good(), { file: 'group-3.json', error: 'Unexpected token' }], NAMES).rows).toEqual(['report group-3.json cannot be read (Unexpected token)'])
    expect(joinReports([good()[0], reportOf(2, ['b', 'd'], { proof: null })], NAMES).rows).toEqual(['report group-2.json carries no proof'])
    const short = reportOf(2, ['b', 'd'], { proof: proofOf(['b']) })
    expect(joinReports([good()[0], short], NAMES).rows).toEqual(['report group-2.json names b,d, but its proof proved b'])
  })
  it('is red when a group is missing, so a part no job proved is never green', () => {
    expect(joinReports([good()[0]], NAMES).rows).toEqual(['parts/b: no group proved it', 'parts/d: no group proved it'])
  })
})

// The closing check in full: judge first, then the join. Every selftest job's report as when each case held.
const selftestOk = (sha) => SELFTEST_JOBS.map((j, i) => ({ file: reportFile(j.key), data: selftestReport({ key: j.key, sha, all: SELFTEST_JOBS.map((x) => x.key), ran: [j.key], held: [j.key], count: { held: 1, of: 1 } }) }))
const needsFor = (groups, run = 'true', over = {}) => ({
  [JOBS.plan]: { result: 'success', outputs: { run, groups: JSON.stringify(groups.map((g) => ({ group: g.group, of: g.of, parts: g.parts.join(',') }))) } },
  [JOBS.check]: { result: run === 'true' ? 'success' : 'skipped' },
  ...Object.fromEntries(SELFTEST_JOBS.map((j) => [j.id, { result: run === 'true' ? 'success' : 'skipped' }])),
  ...over,
})

describe('the closing check, closeRun: judge, then one proof that lights every part', () => {
  const groups = split(NAMES, 2, () => 1)
  const reports = (edit = () => {}) => [...groups.map((g) => {
    const r = reportOf(g.group, g.parts, { of: groups.length })
    edit(r)
    return r
  }), ...selftestOk('abc')]
  const close = (rs, needs = needsFor(groups)) => closeRun({ needs, reports: rs, names: NAMES, sha: 'abc', perJob: 2 })

  it('is green, with the one proof, when every group passed and every part is lit in its proof', () => {
    const v = close(reports())
    expect(v.ok).toBe(true)
    expect(v.rows.at(-1)).toBe(`green: one proof of 4 part(s) from 2 group(s), each part with all ${LIGHTS.length} lights on`)
    expect(Object.keys(v.proof.parts)).toEqual(NAMES)
  })
  it('a light planted off in a proof turns it red by part and light, even when every report says ok', () => {
    const v = close(reports((r) => r.data.group === 2 && (r.data.proof.parts[r.data.parts[0]].lights.noscript = { pass: false, detail: 'planted' })))
    expect(v.ok).toBe(false)
    expect(v.rows).toEqual([`RED parts/${groups[1].parts[0]}: "Printed with no script" is off: planted`])
  })
  it('a group report with no proof, or a proof of another showroom, is red', () => {
    expect(close(reports((r) => r.data.group === 1 && delete r.data.proof)).rows).toEqual(['RED report group-1.json carries no proof'])
    expect(close(reports((r) => r.data.group === 2 && (r.data.proof.foundation = 'G'))).rows).toEqual(['RED group-2.json proved another showroom (foundation G) than group-1.json (F); proofs of different showrooms are never joined'])
  })
  it('does not join when judge is red, and joins nothing when the plan said BarkUI was not touched', () => {
    const red = close(reports(), needsFor(groups, 'true', { [JOBS.check]: { result: 'failure' } }))
    expect(red.ok).toBe(false)
    expect(red.rows).toEqual(['RED the check jobs is red'])
    const quiet = close([], needsFor(groups, 'false'))
    expect(quiet).toEqual({ ok: true, rows: ['green: the plan said BarkUI was not touched, and the check jobs and every selftest job were skipped'], proof: null })
  })
})

describe('node check/merge.mjs over the real part folders', () => {
  const cwd = join(import.meta.dirname, '..')
  const cli = (args) => {
    const { status, stdout, stderr } = spawnSync(process.execPath, ['check/merge.mjs', ...args], { cwd, encoding: 'utf8', env: { ...process.env, BARKUI_PROOF_COPIES: '' } })
    return { code: status, out: stdout, err: stderr }
  }
  const names = partNames(undefined, {})
  const groups = split(names)
  const write = (tag, edit = () => {}) => {
    const dir = join(scratch, tag)
    mkdirSync(dir)
    groups.forEach((g) => {
      const r = reportOf(g.group, g.parts, { of: groups.length })
      edit(r)
      writeFileSync(join(dir, r.file), JSON.stringify(r.data))
    })
    return dir
  }

  it('writes one proof of every part from every group, and prints how many', () => {
    const out = join(scratch, 'green', 'proof.json')
    const head = execFileSync('git', ['rev-parse', 'HEAD'], { cwd, encoding: 'utf8' }).trim()
    const r = cli(['--reports', write('reports-green', ({ data }) => { data.sha = head }), '--out', out])
    expect(r.out).toContain(`green: one proof of ${names.length} part(s) from ${groups.length} group(s), each part with all ${LIGHTS.length} lights on`)
    expect(r.code).toBe(0)
    expect(r.err).toBe('')
    expect(Object.keys(JSON.parse(readFileSync(out, 'utf8')).parts)).toEqual(names)
  }, 30000)

  it('warns about each report from another commit and still writes a valid proof', () => {
    const out = join(scratch, 'other-commit', 'proof.json')
    const r = cli(['--reports', write('reports-other-commit'), '--out', out])
    const head = execFileSync('git', ['rev-parse', 'HEAD'], { cwd, encoding: 'utf8' }).trim()
    for (const { group } of groups)
      expect(r.err).toContain(`merge: warning: report group-${group}.json records abc. HEAD is ${head}.`)
    expect(r.code).toBe(0)
    expect(Object.keys(JSON.parse(readFileSync(out, 'utf8')).parts)).toEqual(names)
  }, 30000)

  it('a light planted off in one group turns the join red by part and light, and writes no proof', () => {
    const [part] = groups.at(-1).parts
    const dir = write('reports-dark', (r) => r.data.group === groups.at(-1).group && (r.data.proof.parts[part].lights.phone = { pass: false, detail: 'planted' }))
    const out = join(scratch, 'dark', 'proof.json')
    const r = cli(['--reports', dir, '--out', out])
    expect(r.code).toBe(1)
    expect(r.out).toContain(`RED parts/${part}: "Phone width" is off: planted`)
    expect(existsSync(out)).toBe(false)
  }, 30000)

  it('node check/jobs.mjs --judge, the closing check, is red by part and light for a light planted off, and green without it', () => {
    const judgeCli = (dir) => {
      const env = { ...process.env, BARKUI_PROOF_COPIES: '', GITHUB_SHA: 'abc', NEEDS: JSON.stringify(needsFor(groups)) }
      try {
        return { code: 0, out: execFileSync(process.execPath, ['check/jobs.mjs', '--judge', dir], { cwd: join(import.meta.dirname, '..'), encoding: 'utf8', env }) }
      } catch (e) {
        return { code: e.status, out: String(e.stdout) }
      }
    }
    const withSelftest = (dir) => {
      for (const r of selftestOk('abc')) writeFileSync(join(dir, r.file), JSON.stringify(r.data))
      return dir
    }
    const green = judgeCli(withSelftest(write('judge-green')))
    expect(green.out).toContain(`green: one proof of ${names.length} part(s) from ${groups.length} group(s)`)
    expect(green.code).toBe(0)
    const [part] = groups[0].parts
    const red = judgeCli(withSelftest(write('judge-dark', (r) => r.data.group === 1 && (r.data.proof.parts[part].lights.pressed = { pass: false, detail: 'planted' }))))
    expect(red.out).toContain(`RED parts/${part}: "Pressed by real keys" is off: planted`)
    expect(red.code).toBe(1)
  }, 30000)

  it('joins the proofs a machine holds, a part no group proved left dark, and refuses two showrooms', () => {
    const dir = join(scratch, 'proofs')
    mkdirSync(dir)
    const [dark, ...proved] = groups[0].parts
    writeFileSync(join(dir, 'group-1.json'), JSON.stringify(proofOf(proved)))
    const out = join(scratch, 'local', 'proof.json')
    const r = cli(['--proofs', dir, '--out', out])
    expect(r.code).toBe(0)
    expect(r.out).toContain(`merge: ${proved.length} of ${names.length} part(s) from 1 proof(s) written`)
    if (names.length > 1) expect(r.out).toContain(`parts/${dark}: no group proved it`)
    expect(readProofs(dir).map((p) => p.from)).toEqual(['group-1.json'])
    writeFileSync(join(dir, 'group-2.json'), JSON.stringify(proofOf(['zz'], { foundation: 'G' })))
    const two = cli(['--proofs', dir, '--out', out])
    expect(two.code).toBe(1)
    expect(two.out).toContain('merge: group-2.json proved another showroom (foundation G) than group-1.json (F)')
  }, 30000)
})

describe('the page from a joined proof', () => {
  const part = (name) => ({ name, hash: `h-${name}`, example: '<p>x</p>', json: { family: 'f', element: 'ui-x', summary: 's' } })
  const lit = (html, name) => {
    const at = html.indexOf(`id="part-${name}"`)
    const section = html.slice(at, html.indexOf('</section>', at))
    return (section.match(/data-on="true"/g) ?? []).length
  }
  it('lights every part each run proved, says it joins them, and leaves a part no run proved dark', () => {
    const { proof } = mergeProofs([{ from: 'group-1.json', proof: proofOf(['a']) }, { from: 'group-2.json', proof: proofOf(['b'], { ranAt: '2026-12-09T11:00:00.000Z' }) }])
    const html = renderPage({ parts: ['a', 'b', 'c'].map(part), proof, skins: ['s'], foundation: 'F', uiSdkVersion: '0' })
    expect(lit(html, 'a')).toBe(LIGHTS.length)
    expect(lit(html, 'b')).toBe(LIGHTS.length)
    expect(lit(html, 'c')).toBe(0)
    expect(html).toContain('not run yet')
    expect(html).toContain('Proof lights from the check runs ending at <time datetime="2026-12-09T11:00:00.000Z">2026-12-09 11:00 UTC</time> in Chromium 1. They join 2 group runs, which proved 2 of the 3 parts here.')
  })
  it('excludes changed parts and proofs of another showroom from the header count', () => {
    const { proof } = mergeProofs([{ from: 'group-1.json', proof: proofOf(['a', 'b']) }])
    const parts = [part('a'), { ...part('b'), hash: 'changed' }]
    const page = (foundation) => renderPage({ parts, proof, skins: ['s'], foundation, uiSdkVersion: '0' })
    expect(page('F')).toContain('which proved 1 of the 2 parts here.')
    const other = page('G')
    expect(other).toContain('which proved 0 of the 2 parts here.')
    expect(lit(other, 'a') + lit(other, 'b')).toBe(0)
  })
  it('shows each error with its group in the header and turns off every proof light', () => {
    const first = proofOf(['a'], { errors: ['console: <boom>'] })
    first.parts.a.failed = 'a step timed out'
    const { proof } = mergeProofs([
      { from: 'group-1.json', proof: first },
      { from: 'group-2.json', proof: proofOf(['b'], { errors: ['request refused'] }) },
    ])
    expect(proof.errors).toEqual(['group-1.json: console: <boom>', 'group-2.json: request refused'])
    const html = renderPage({ parts: ['a', 'b'].map(part), proof, skins: ['s'], foundation: 'F', uiSdkVersion: '0' })
    const header = html.slice(html.indexOf('<header'), html.indexOf('</header>'))
    expect(header).toContain('every proof light is off')
    expect(header).toContain('<li>group-1.json: console: &lt;boom&gt;</li>')
    expect(header).toContain('<li>group-2.json: request refused</li>')
    expect(lit(html, 'a') + lit(html, 'b')).toBe(0)
  })
})
