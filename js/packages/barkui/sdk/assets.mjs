import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'

const require = createRequire(import.meta.url)
const webManifest = () => require.resolve('@ui-sdk/web/package.json')

export const installedUiSdkVersion = () => JSON.parse(readFileSync(webManifest(), 'utf8')).version
export const webCssPath = () => join(dirname(webManifest()), 'browser', 'web.css')
export const readWebCss = () => readFileSync(webCssPath(), 'utf8')

let customElementsCache
export function readCustomElements() {
  return (customElementsCache ??= JSON.parse(readFileSync(join(dirname(webManifest()), 'custom-elements.json'), 'utf8')))
}

export function readCoreFoundation(file) {
  const core = dirname(require.resolve('@ui-sdk/core/package.json'))
  return readFileSync(join(core, 'dist', 'foundation', file), 'utf8')
}
