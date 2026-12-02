// Throwaway: times each child run the wall test makes, on its own, from js/packages/barkui.
import { spawnSync } from 'node:child_process'
const run = (code, wall) => {
  const t = performance.now()
  spawnSync(process.execPath, [...(wall ? ['--import', './check/load-wall.mjs'] : []), '--input-type=module', '-e', code], { encoding: 'utf8' })
  return Math.round(performance.now() - t)
}
const cases = {
  'walled, refused (main and fix)': ["await import('playwright')", true],
  'no wall, loads the whole library (main)': ["await import('playwright'); console.log('loaded')", false],
  'no wall, resolves the name only (fix)': ["console.log(import.meta.resolve('playwright'))", false],
  'no wall, acts.mjs (the next test)': ["await import('./check/acts.mjs')", false],
}
for (const [k, [code, wall]] of Object.entries(cases)) console.log(`WALLTIME ${k}: ${[0, 1, 2].map(() => run(code, wall)).join(' / ')} ms`)
