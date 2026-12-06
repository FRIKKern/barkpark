// Writes the showroom's screen as an HTML page of coloured cells, for a quick look in a browser
// between real terminal captures: node shot.ts out.html [columns rows] [part] [key=value ...] [keys:a,b]
import { writeFileSync } from "node:fs"
import { createTestApp } from "tui"
import { options, reset } from "./showroom.ts"

const out = process.argv[2] ?? "shot.html"
const columns = Number(process.argv[3] ?? 120)
const rows = Number(process.argv[4] ?? 40)
const part = process.argv[5] ?? "button"
const view: Record<string, string> = {}
let presses: string[] = []
for (const a of process.argv.slice(6)) {
  if (a.startsWith("keys:")) presses = a.slice(5).split(",")
  else {
    const [k, v] = a.split("=")
    view[k] = v
  }
}
reset(view as never, part)
const app = createTestApp({ ...options, columns, rows })
for (const k of presses) {
  if (k.startsWith("type:")) app.type(k.slice(5))
  else if (k.startsWith("wait:")) app.advance(Number(k.slice(5)))
  else app.press(k)
}
app.screen()
// Block and line glyphs drawn as a terminal font draws them, so the look is judged, not the browser's fallback font.
const Q: Record<string, number> = { "▘": 1, "▝": 2, "▀": 3, "▖": 4, "▌": 5, "▞": 6, "▛": 7, "▗": 8, "▚": 9, "▐": 10, "▜": 11, "▄": 12, "▙": 13, "▟": 14, "█": 15 }
function glyph(ch: string, fg: string): string | null {
  const g = (x: number, y: number, w: number, h: number) => `linear-gradient(${fg},${fg}) ${x}% ${y}%/${w}% ${h}% no-repeat`
  const parts: string[] = []
  const q = Q[ch]
  if (q !== undefined) {
    if (q & 1) parts.push(`linear-gradient(${fg},${fg}) 0 0/50% 50% no-repeat`)
    if (q & 2) parts.push(`linear-gradient(${fg},${fg}) 100% 0/50% 50% no-repeat`)
    if (q & 4) parts.push(`linear-gradient(${fg},${fg}) 0 100%/50% 50% no-repeat`)
    if (q & 8) parts.push(`linear-gradient(${fg},${fg}) 100% 100%/50% 50% no-repeat`)
    return parts.join(",")
  }
  const L = (pos: string, size: string) => `linear-gradient(${fg},${fg}) ${pos}/${size} no-repeat`
  switch (ch) {
    case "▁": return L("0 100%", "100% 12.5%")
    case "▔": return L("0 0", "100% 12.5%")
    case "▏": return L("0 0", "12.5% 100%")
    case "▕": return L("100% 0", "12.5% 100%")
    case "▎": return L("0 0", "25% 100%")
    case "─": return L("0 50%", "100% 1px")
    case "━": return L("0 50%", "100% 3px")
    case "│": return L("50% 0", "1px 100%")
    case "┃": return L("50% 0", "3px 100%")
    case "┌": case "╭": return `${L("100% 50%", "50% 1px")},${L("50% 100%", "1px 50%")}`
    case "┐": case "╮": return `${L("0 50%", "50% 1px")},${L("50% 100%", "1px 50%")}`
    case "└": case "╰": return `${L("100% 50%", "50% 1px")},${L("50% 0", "1px 50%")}`
    case "┘": case "╯": return `${L("0 50%", "50% 1px")},${L("50% 0", "1px 50%")}`
  }
  void g
  return null
}
const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;")
const col = (c: string | number, fallback: string) => (typeof c === "string" && c.startsWith("#") ? c : fallback)
let html = ""
for (let y = 0; y < rows; y++) {
  let line = ""
  for (let x = 0; x < columns; x++) {
    const c = app.cell(x, y)
    if (c.text === "") continue
    let fg = col(c.fg, "#888")
    let bg = col(c.bg, "transparent")
    if (c.inverse) [fg, bg] = [bg, fg]
    const deco = c.underline ? "text-decoration:underline;" : ""
    const drawn = glyph(c.text, fg)
    if (drawn) line += `<span style="background:${drawn},${bg === "transparent" ? "transparent" : `linear-gradient(${bg},${bg})`}"> </span>`
    else line += `<span style="color:${fg};background:${bg};${c.bold ? "font-weight:700;" : ""}${deco}">${esc(c.text)}</span>`
  }
  html += `<div class="r">${line}</div>`
}
writeFileSync(
  out,
  `<!doctype html><meta charset="utf-8"><style>body{margin:0;background:#777}.s{display:inline-block;font:15px/18px "SF Mono",Menlo,monospace;white-space:pre}.r{height:18px}.r span{display:inline-block;width:9px;height:18px;overflow:visible}</style><div class="s">${html}</div>`,
)
console.log(`${out}: ${columns}x${rows} ${part}, focus ${app.focused()}`)
