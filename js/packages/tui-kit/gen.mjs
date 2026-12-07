// node gen.mjs: reads BarkUI's own sources in this repo (the tokens sheet and every part.json) and
// writes data/tokens.ts and data/parts.ts. Nothing is typed by hand: a skin, a surface or a part's
// words change only when BarkUI's do. Run it again after a skin or a part changes.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import * as prettier from "prettier"

const root = import.meta.dirname
const repo = join(root, "..", "..", "..")
const sheet = readFileSync(join(repo, "api/priv/barkui/tokens.css"), "utf8")

/** hsl(h s% l% [/ a]) as #rrggbb, with its alpha. */
function hsl(text) {
  const m = text.match(/hsl\(\s*([\d.]+)\s+([\d.]+)%\s+([\d.]+)%(?:\s*\/\s*([\d.]+))?\s*\)/)
  if (!m) throw new Error(`not an hsl colour: ${text}`)
  const h = Number(m[1]) / 360, s = Number(m[2]) / 100, l = Number(m[3]) / 100
  const a = m[4] === undefined ? 1 : Number(m[4])
  const f = (n) => {
    const k = (n + h * 12) % 12
    const c = l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1))
    return Math.round(c * 255).toString(16).padStart(2, "0")
  }
  return { hex: `#${f(0)}${f(8)}${f(4)}`, alpha: a }
}

// Each skin's block: [data-skin="name"] { --bark-<surface>-<name>: light-dark(L, D); ... }
const skins = {}
const blocks = sheet.split(/\n(?=(?::root,\n)?\[data-skin="[\w-]+"\])/)
for (const block of blocks) {
  const name = block.match(/\[data-skin="([\w-]+)"\]/)?.[1]
  if (!name) continue
  const skin = (skins[name] ??= {})
  for (const m of block.matchAll(/--bark-(base|raised|sunken|inverse)-([\w-]+):\s*light-dark\((hsl\([^)]*\)),\s*(hsl\([^)]*\))\);/g)) {
    const [, surface, token, light, dark] = m
    const L = hsl(light), D = hsl(dark)
    ;(skin[surface] ??= {})[token] = L.alpha < 1 ? [L.hex, D.hex, L.alpha] : [L.hex, D.hex]
  }
}
const names = Object.keys(skins)
if (names.length !== 6) throw new Error(`expected 6 skins, read ${names.join(", ")}`)

// The parts: each part.json's name, family, element, summary and "Not covered" notes.
const partsDir = join(repo, "js/packages/barkui/parts")
const parts = readdirSync(partsDir).sort().map((dir) => {
  const json = JSON.parse(readFileSync(join(partsDir, dir, "part.json"), "utf8"))
  return {
    name: json.name,
    family: json.family,
    element: json.element,
    summary: json.summary,
    notCovered: (json.notCovered ?? []).map((x) => ({ name: x.name, why: x.why })),
  }
})
const version = JSON.parse(readFileSync(join(repo, "js/packages/barkui/package.json"), "utf8"))
const sdk = Object.entries({ ...version.dependencies, ...version.devDependencies }).find(([k]) => k === "@ui-sdk/web")?.[1] ?? "?"

// --check: write nothing; fail when the committed files differ from what this run would write (the
// drift test runs it).
const check = process.argv.includes("--check")
const drift = []
async function emit(file, raw) {
  // Generated files are prettier-clean (js CI checks src/**), in the repo's own style.
  const text = await prettier.format(raw, { ...(await prettier.resolveConfig(file)), filepath: file })
  if (check) {
    if (!existsSync(file) || readFileSync(file, "utf8") !== text) drift.push(file)
    return
  }
  writeFileSync(file, text)
}
if (!check) mkdirSync(join(root, "src", "data"), { recursive: true })
// The knit corners: the cell spec's glyph tables (design/barkui-tui.json), shared with the Go kit.
const spec = JSON.parse(readFileSync(join(repo, "design/barkui-tui.json"), "utf8"))
for (const kind of ["edged", "filled"])
  for (const corner of ["square", "stitch", "soft", "round"])
    if (!spec.knit?.[kind]?.[corner]) throw new Error(`design/barkui-tui.json has no knit.${kind}.${corner}`)
await emit(join(root, "src/data/knit.json"), JSON.stringify({ generatedBy: "gen.mjs from design/barkui-tui.json; do not edit", edged: spec.knit.edged, filled: spec.knit.filled }))

// The data as JSON (data, not source); src/data/tokens.ts and parts.ts are the typed doors to it.
await emit(join(root, "src/data/tokens.json"), JSON.stringify({ generatedBy: "gen.mjs from api/priv/barkui/tokens.css; do not edit", names, skins }))
await emit(
  join(root, "src/data/parts.json"),
  JSON.stringify({ generatedBy: "gen.mjs from js/packages/barkui/parts/*/part.json; do not edit", uiSdk: sdk.replace(/^[\^~]/, ""), parts }),
)
if (check && drift.length) {
  console.error(`gen --check: ${drift.join(", ")} would change; run \`node gen.mjs\` and commit the result`)
  process.exit(1)
}
console.log(`gen${check ? " --check" : ""}: ${names.length} skins (${names.join(", ")}), ${parts.length} parts, UI SDK ${sdk}`)
