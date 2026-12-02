// Throwaway: plants a break in js/packages/barkui/check/load-wall.mjs.
//   open: the wall lets the library load (the refusal is never thrown).
//   late: the wall still refuses by name, but only after the library's first file was read.
import { readFileSync, writeFileSync } from 'node:fs'
const [plant, file] = process.argv.slice(2)
let s = readFileSync(file, 'utf8')
const RESOLVE = `    resolve(specifier, context, next) {
      const no = refusedLoad(specifier, context.parentURL)
      if (no) throw new Error(no)
      return next(specifier, context)
    },
`
if (!s.includes(RESOLVE)) throw new Error('resolve hook not found')
if (plant === 'open') s = s.replace('if (no) throw new Error(no)', 'if (no) void no')
else if (plant === 'late') {
  s = s.replace(RESOLVE, `    resolve(specifier, context, next) {
      const got = next(specifier, context)
      const no = refusedLoad(specifier, context.parentURL)
      if (no) LATE.set(got.url, no)
      return got
    },
    load(url, context, next) {
      const got = next(url, context)
      if (LATE.has(url)) throw new Error(LATE.get(url))
      return got
    },
`)
  s = s.replace('if (!globalThis[LOAD_WALL]) {', 'const LATE = new Map()\nif (!globalThis[LOAD_WALL]) {')
} else throw new Error(`no plant ${plant}`)
writeFileSync(file, s)
console.log(`planted ${plant}`)
