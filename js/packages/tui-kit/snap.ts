// Draws the showroom with no terminal and prints it: node snap.ts [columns rows] [part] [key=value ...] [keys:tab,tab,enter]
import { createTestApp } from 'tui'
import { options, reset } from './showroom.ts'
const columns = Number(process.argv[2] ?? 120)
const rows = Number(process.argv[3] ?? 40)
const part = process.argv[4] ?? 'button'
const view: Record<string, string> = {}
let presses: string[] = []
for (const a of process.argv.slice(5)) {
  if (a.startsWith('keys:')) presses = a.slice(5).split(',')
  else {
    const [k, v] = a.split('=')
    view[k] = v
  }
}
reset(view as never, part)
const app = createTestApp({ ...options, columns, rows })
for (const k of presses) {
  if (k.startsWith('type:')) app.type(k.slice(5))
  else if (k.startsWith('wait:')) app.advance(Number(k.slice(5)))
  else app.press(k)
}
const lines = app.screen() as unknown as string[]
const out = Array.isArray(lines) ? lines : String(lines).split('\n')
while (out.length < rows) out.push('')
console.log(`=== ${part} ${columns}x${rows} focus=${app.focused()}`)
console.log(out.map((l) => `|${l.padEnd(columns)}|`).join('\n'))
