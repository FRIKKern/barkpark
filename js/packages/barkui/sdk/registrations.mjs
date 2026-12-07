import { readdirSync } from 'node:fs'
import { join } from 'node:path'

export const families = ['action', 'form', 'navigation', 'overlay']
export const registrationFiles = families.flatMap((family) =>
  readdirSync(join(import.meta.dirname, family))
    .filter((file) => file.endsWith('.mjs'))
    .map((file) => `${family}/${file}`),
)

const behaviors = new Map()
for (const file of registrationFiles) {
  const name = file.split('/')[1].slice(0, -4)
  if (behaviors.has(name)) throw new Error(`UI SDK behavior ${name} appears in more than one family`)
  behaviors.set(name, join(import.meta.dirname, file))
}

export const hasBehavior = (name) => behaviors.has(name)

export function registrationPaths(parts) {
  return [...new Set(parts.flatMap((part) => part.json.imports.map((name) => behaviors.get(name))))]
}

export function registrationCalls(parts) {
  return registrationPaths(parts).map((path) => `require(${JSON.stringify(path)})`)
}
