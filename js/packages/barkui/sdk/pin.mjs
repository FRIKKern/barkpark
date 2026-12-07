import { readFileSync } from 'node:fs'

export const UI_SDK_PACKAGES = ['@ui-sdk/core', '@ui-sdk/web']
const workspace = new URL('../../../pnpm-workspace.yaml', import.meta.url)

// This version is written once as a YAML anchor. pnpm reads both catalog
// entries from it, and the generators can read the pin before an SDK install.
export function readUiSdkPin() {
  const text = readFileSync(workspace, 'utf8')
  const version = text.match(/^  '@ui-sdk\/core': &ui-sdk (\d+\.\d+\.\d+(?:-[\w.-]+)?)$/m)?.[1]
  if (!version || !/^  '@ui-sdk\/web': \*ui-sdk$/m.test(text)) {
    throw new Error('js/pnpm-workspace.yaml must pin both UI SDK packages with the &ui-sdk catalog anchor')
  }
  return version
}
