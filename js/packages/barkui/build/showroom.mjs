// node build/showroom.mjs: writes dist/showroom/, one static page that opens
// from disk with no server and no network. Every part comes from discovery;
// nothing here names a part.
import { mkdirSync, readFileSync, readdirSync, writeFileSync, existsSync, cpSync } from 'node:fs'
import { createRequire } from 'node:module'
import { basename, join } from 'node:path'
import * as esbuild from 'esbuild'
import { lintPartCss, inPartsLayer } from './css-lint.mjs'
import { discoverParts, hashFiles, partsDir } from './parts.mjs'
import { renderPage } from './page.mjs'
import { installedUiSdkVersion, webCssPath } from '../sdk/assets.mjs'
import { registrationCalls, registrationFiles } from '../sdk/registrations.mjs'
import { componentForTag } from '../react/components.mjs'

export const root = join(import.meta.dirname, '..')
export const outDir = join(root, 'dist', 'showroom')
export const proofPath = join(root, 'dist', 'proof.json')
// The one source of the skins. Copied into dist at build time, never committed twice.
export const tokensPath = join(root, '..', '..', '..', 'api', 'priv', 'barkui', 'tokens.css')
// The faces and their @font-face sheet, copied into dist/showroom/fonts/ beside the page.
export const fontsDir = join(root, 'fonts')

const require = createRequire(import.meta.url)
export const uiSdkVersion = installedUiSdkVersion()

/** Skin names, read from the sheet itself. */
export function skinNames(tokensCss) {
  return [...new Set([...tokensCss.matchAll(/\[data-skin="([\w-]+)"\]/g)].map((m) => m[1]))]
}

/** What every part's proof rests on, including the other stages and the script they run together. */
function foundationHash(parts, bundle, styles) {
  const check = readdirSync(join(root, 'check')).filter((f) => f.endsWith('.mjs') && f !== 'shots.mjs')
  const sdk = readdirSync(join(root, 'sdk')).filter((f) => f.endsWith('.mjs'))
  const fonts = readdirSync(fontsDir).filter((f) => f === 'fonts.css' || f.endsWith('.woff2'))
  return hashFiles([
    ...styles,
    ...fonts.map((f) => [`fonts/${f}`, readFileSync(join(fontsDir, f))]),
    ['ui-sdk', uiSdkVersion],
    ...['controls.mjs', 'page.mjs', 'react-face.mjs', 'sheet-waits.mjs', 'showroom.mjs'].map((f) => [`build/${f}`, readFileSync(join(root, 'build', f))]),
    ...[...sdk, ...registrationFiles].map((f) => [`sdk/${f}`, readFileSync(join(root, 'sdk', f))]),
    ['react/components.mjs', readFileSync(join(root, 'react', 'components.mjs'))],
    ['react', require('react/package.json').version],
    ['react-dom', require('react-dom/package.json').version],
    ...check.map((f) => [`check/${f}`, readFileSync(join(root, 'check', f))]),
    ...parts.map((part) => [`parts/${part.name}`, part.hash]),
    ...bundle.map(({ path, contents }) => [`bundle/${basename(path)}`, contents]),
  ])
}

/** Showroom only: `data-pin="hover"` (or active, focus-visible, checked) holds that state for viewing. Selectors ignore
    case, so this does too; the check reads every part's pinned rules back from the browser and refuses a state
    the pin did not reach (check/cssom.mjs). */
export function pinStates(css) {
  return css.replace(/(?<!\(\s*(?:any-)?hover\s*):(hover|active|focus-visible|checked)(?![-\w])/gi, (_, s) => `:is(:${s.toLowerCase()}, [data-pin~="${s.toLowerCase()}"])`)
}

async function bundleShowroom(parts, out, bare) {
  // Classic script so the page runs from file://. Mount React before defining
  // the custom elements, then upgrade both faces through the same UI SDK entries.
  const demos = bare ? [] : parts.filter((p) => p.demo)
  const hasReact = parts.some((p) => p.json.react)
  const start = [
    ...registrationCalls(parts),
    ...demos.map((p, i) => `demo${i}(document.querySelector(${JSON.stringify(`[data-part="${p.name}"]`)}))`),
    `require(${JSON.stringify(join(root, 'build', 'controls.mjs'))})`,
  ]
  const entry = [
    ...demos.map((p, i) => `import demo${i} from ${JSON.stringify(p.demo)}`),
    ...(hasReact ? [
      `require(${JSON.stringify(join(root, 'build', 'react-face.mjs'))}).mountReactFaces()`,
      // Mutation observers see the React nodes before a demo can open a box or move them.
      'queueMicrotask(() => {',
      ...start,
      '})',
    ] : start),
  ].join('\n')
  const { outputFiles } = await esbuild.build({
    stdin: { contents: entry, resolveDir: root, sourcefile: 'showroom-entry.js' },
    bundle: true,
    format: 'iife',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    target: 'es2022',
    legalComments: 'none',
    outfile: join(out, 'showroom.js'),
    write: false,
    logLevel: 'warning',
  })
  return outputFiles
}

// `bare` leaves every demo out for the check's style baseline. `plantCss` adds a selftest sheet after lint.
// `showNames` limits a group's proof page, whose lights still depend on the full showroom that was checked.
export async function buildShowroom({ dir = partsDir, out = outDir, proof: proofFile = proofPath, quiet = false, bare = false, plantCss = '', showNames = null } = {}) {
  const parts = discoverParts(dir)
  for (const part of parts) {
    if (part.json.react && !componentForTag(part.json.element))
      throw new Error(`parts/${part.name}: no React component for <${part.json.element}>`)
  }
  const lint = parts.flatMap((p) => lintPartCss(p.css).map((f) => `parts/${p.name}/part.css ${f}`))
  if (lint.length) throw new Error(`part.css may only read --ui-* and --bark-* colours:\n  ${lint.join('\n  ')}`)

  mkdirSync(out, { recursive: true })
  const tokens = readFileSync(tokensPath)
  writeFileSync(join(out, 'tokens.css'), tokens)
  cpSync(fontsDir, join(out, 'fonts'), { recursive: true })
  // The check's reference tab (check/drawn.mjs) draws labels alone in the same faces, so it loads them too.
  writeFileSync(join(out, 'reference.html'), '<!doctype html><html><head><link rel="stylesheet" href="fonts/fonts.css"></head><body></body></html>\n')

  const shown = showNames ? parts.filter((part) => showNames.includes(part.name)) : parts
  const projected = shown.length !== parts.length
  const sdkCss = readFileSync(webCssPath())
  const baseCss = readFileSync(join(root, 'css', 'base.css'))
  const showroomCss = readFileSync(join(root, 'build', 'showroom.css'))
  const shared = [
    '@layer ui-sdk, bark-base, bark-parts, bark-corner, bark-focus;',
    sdkCss.toString('utf8'),
    baseCss.toString('utf8'),
  ]
  const withParts = (list) => [...shared, ...list.map((p) => `/* parts/${p.name}/part.css */\n${inPartsLayer(p.css)}`)].join('\n')
  const appCss = withParts(parts)
  const barkuiCss = pinStates(appCss) + (plantCss ? `\n/* selftest plant */\n${plantCss}\n` : '')
  writeFileSync(join(out, 'app.css'), projected ? withParts(shown) : appCss)
  writeFileSync(join(out, 'barkui.css'), barkuiCss)
  writeFileSync(join(out, 'showroom.css'), showroomCss)

  const bundle = await bundleShowroom(parts, out, bare)
  const foundation = foundationHash(parts, bundle, [
    ['ui-sdk/web.css', sdkCss],
    ['base.css', baseCss],
    ['tokens.css', tokens],
    ['showroom.css', showroomCss],
    ['app.css', appCss],
    ['barkui.css', barkuiCss],
  ])
  const shownBundle = projected ? await bundleShowroom(shown, out, bare) : bundle
  for (const { path, contents } of shownBundle) {
    writeFileSync(path, contents)
  }

  const proof = existsSync(proofFile) ? JSON.parse(readFileSync(proofFile, 'utf8')) : null
  const html = renderPage({ parts: shown, proof, skins: skinNames(tokens.toString('utf8')), foundation, uiSdkVersion })
  const ids = [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])
  const twice = ids.filter((id, i) => ids.indexOf(id) !== i)
  if (twice.length) throw new Error(`the showroom page prints id "${twice[0]}" more than once`)
  writeFileSync(join(out, 'index.html'), html)
  if (!quiet) console.log(`showroom: ${shown.length} part(s) -> ${join(out, 'index.html')}${proof ? `, proof from ${proof.ranAt}` : ', no check run yet'}`)
  return { parts, foundation, file: join(out, 'index.html') }
}

if (process.argv[1] === import.meta.filename) {
  buildShowroom().catch((e) => {
    console.error(`showroom: ${e.message}`)
    process.exit(1)
  })
}
