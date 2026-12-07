import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { load } from 'js-yaml'
import { expect, it } from 'vitest'
import { sdkReferences } from '../check/sdk-imports.mjs'
import { installedUiSdkVersion } from '../sdk/assets.mjs'
import { readUiSdkPin, UI_SDK_PACKAGES } from '../sdk/pin.mjs'

const [core, web] = UI_SDK_PACKAGES
const barkui = 'js/packages/barkui'

it('finds literal SDK imports and dependencies in tracked and new files outside the seam', () => {
  const root = mkdtempSync(join(tmpdir(), 'barkui-sdk-imports-'))
  try {
    const git = (...args) => execFileSync('git', args, { cwd: root })
    const write = (file, text) => {
      mkdirSync(dirname(join(root, file)), { recursive: true })
      writeFileSync(join(root, file), text + '\n')
    }
    const app = 'apps/example/app/page.tsx'
    const part = `${barkui}/parts/button/part.json`
    const newPart = `${barkui}/parts/button/demo.mjs`
    const newSeamFile = `${barkui}/sdk/extra.mjs`
    const hook = 'api/assets/js/hook.cjs'
    const sheet = 'packages/example/index.css'
    const manifest = 'web/package.json'
    const barkuiManifest = `${barkui}/package.json`
    const catalog = `  "dependencies": {
    "${web}": "catalog:"
  }`

    git('init', '-q')
    write(app, 'export default function Page() {}')
    write(part, '{"imports":["button"]}')
    git('add', app, part)
    write(`${barkui}/sdk/action/button.mjs`, `import '${web}/button'`)
    write(barkuiManifest, `{
${catalog}
}`)
    write('README.md', `Example package: \`${web}\``)
    write('.gitignore', 'dist/')
    write('dist/showroom.js', `import '${web}'`)
    expect(sdkReferences(root)).toEqual([])

    write(app, `\nimport '${web}/button'`)
    write(part, `{"imports":["${web}/button"]}`)
    write(newPart, `const sdk = import(${JSON.stringify(web)})`)
    write(newSeamFile, `export * from '${web}'`)
    write(hook, `const sdk = require('${core}')`)
    write(sheet, `@import "${web}/web.css";`)
    write(barkuiManifest, `{
${catalog},
  "scripts":{"plant":"node -e import('${web}')"}
}`)
    write(manifest, `{"dependencies":{"${web}":"*"}}`)

    expect(sdkReferences(root).map((hit) => hit.split(':', 2).join(':')).sort()).toEqual(
      [`${app}:2`, `${barkuiManifest}:5`, ...[part, newPart, newSeamFile, hook, sheet, manifest].map((file) => `${file}:1`)].sort(),
    )
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

it('pnpm, the showroom and the generators read one exact SDK pin', () => {
  const workspace = load(readFileSync(new URL('../../../pnpm-workspace.yaml', import.meta.url), 'utf8'))
  const pin = readUiSdkPin()
  expect(workspace.catalog[core]).toBe(pin)
  expect(workspace.catalog[web]).toBe(pin)
  expect(installedUiSdkVersion()).toBe(pin)
})
