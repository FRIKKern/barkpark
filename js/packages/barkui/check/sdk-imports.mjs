// All source paths in the checkout, including new files that git would add.
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { readUiSdkPin, UI_SDK_PACKAGES } from '../sdk/pin.mjs'
import { families } from '../sdk/registrations.mjs'

const repo = new URL('../../../../', import.meta.url)
const barkui = 'js/packages/barkui'
const manifest = `${barkui}/package.json`
const catalogLines = UI_SDK_PACKAGES.map((name) => `"${name}": "catalog:"`)
const allowed = [
  'js/pnpm-workspace.yaml',
  'js/pnpm-lock.yaml',
  ...['assets', 'pin'].map((name) => `${barkui}/sdk/${name}.mjs`),
]

export function sdkReferences(dir) {
  const scope = UI_SDK_PACKAGES[0].split('/')[0]
  const result = spawnSync('git', [
    'grep', '--no-color', '--untracked', '-nIF',
    '-e', `${scope}/`, '-e', '@barkpark/' + 'ui-sdk',
    '--', '.', ':(exclude,glob,icase)**/*.md',
    ...allowed.map((file) => `:(exclude,literal)${file}`),
    ...families.map((family) => `:(exclude,glob)${barkui}/sdk/${family}/*.mjs`),
  ], { cwd: dir, encoding: 'utf8' })
  if (result.status === 1) return []
  if (result.status !== 0) throw new Error(result.error?.message ?? result.stderr.trim())
  return result.stdout.trimEnd().split('\n').filter((hit) => {
    if (!hit.startsWith(`${manifest}:`)) return true
    const contents = hit.slice(manifest.length + 1).replace(/^\d+:/, '').trim().replace(/,$/, '')
    return !catalogLines.includes(contents)
  })
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const hits = sdkReferences(fileURLToPath(repo))
  if (hits.length) {
    console.error('UI SDK references belong in a BarkUI SDK seam (js/packages/barkui/sdk/):')
    for (const hit of hits) console.error(hit)
    process.exitCode = 1
  } else {
    const pkg = JSON.parse(readFileSync(new URL(manifest, repo), 'utf8'))
    if (!UI_SDK_PACKAGES.every((name) => pkg.dependencies?.[name] === 'catalog:')) {
      throw new Error('BarkUI must use the shared UI SDK catalog pin for both dependencies')
    }
    console.log(`BarkUI SDK seam: pass (UI SDK ${readUiSdkPin()})`)
  }
}
