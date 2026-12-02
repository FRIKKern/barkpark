// Throwaway: reads the barkui vitest JSON report and writes each tests/wall.test.mjs test's time.
import { appendFileSync, readFileSync } from 'node:fs'
const [file, label, strict] = process.argv.slice(2)
const r = JSON.parse(readFileSync(file, 'utf8'))
const TARGET = 'refuses the library in a run, by name, before it loads'
const lines = [`### ${label}`, `barkui suite: ${r.numPassedTests} passed, ${r.numFailedTests} failed, of ${r.numTotalTests}; success=${r.success}`]
let target
for (const f of r.testResults) {
  if (!f.name.endsWith('/tests/wall.test.mjs')) continue
  for (const a of f.assertionResults) {
    lines.push(`- ${a.status} ${Math.round(a.duration ?? -1)} ms: ${a.ancestorTitles.join(' > ')} > ${a.title}`)
    if (a.title === TARGET) target = a
  }
}
lines.push(`WALLFLAKE target=${target?.status} ms=${Math.round(target?.duration ?? -1)} suite_failed=${r.numFailedTests}`)
console.log(lines.join('\n'))
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, lines.join('\n') + '\n')
if (strict === 'strict' && (r.numFailedTests !== 0 || target?.status !== 'passed')) process.exit(1)
