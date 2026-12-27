// The showroom's check, run with no terminal (tui's createTestApp): every part at 80x24, 120x40 and
// 200x60, scrolled top to bottom and tabbed through, with no knit box or panel cut in half at an edge; every part in 6 skins, light and dark, on 4 surfaces; the contrast rules BarkUI's
// own check holds; and each part pressed by real keys. It writes proof.json, which lights the
// showroom's proof lights, on only for what this run proved.
//
//   node check.ts            all of it
//   node check.ts button     one part
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { createTestApp } from 'tui'
import { K } from './src/paint.ts'
import { contrast, palette, SKINS_LIST, SURFACES } from './src/theme.ts'
import { PARTS } from './src/data/parts.ts'
import { SCRIPTS } from './check-keys.ts'
import { options, reset, state } from './showroom.ts'

type App = ReturnType<typeof createTestApp>
const SIZES: [number, number][] = [
  [80, 24],
  [120, 40],
  [200, 60],
]

function lines(app: App) {
  const raw = app.screen() as unknown
  return Array.isArray(raw) ? (raw as string[]) : String(raw).split('\n')
}

/**
 * No knit box or panel drawn cut by an edge in this frame (paint.ts guards box() and panel(); a ring,
 * a line of words or a fill is clipped, never measured here). tui's screen is a fixed grid, so a line
 * "over the width" cannot happen and is not claimed.
 */
function frameFaults(app: App, _columns: number, where: string) {
  app.screen()
  return K.partials.map((p) => `${where}: half a box on screen: ${p}`)
}

export function sizes(part: string) {
  const faults: string[] = []
  for (const [columns, rows] of SIZES) {
    reset({}, part)
    const app = createTestApp({ ...options, columns, rows })
    faults.push(...frameFaults(app, columns, `${columns}x${rows} top`))
    // Scroll to the bottom a page at a time; every frame whole.
    let last = -1
    for (let i = 0; i < 40 && state.scroll !== last; i++) {
      last = state.scroll
      app.press('pagedown')
      faults.push(...frameFaults(app, columns, `${columns}x${rows} scroll ${state.scroll}`))
    }
    // Tab through every control: the page follows the focus, and every frame stays whole.
    reset({}, part)
    const tabbing = createTestApp({ ...options, columns, rows })
    const seen = new Set<string>()
    for (let i = 0; i < 60; i++) {
      tabbing.press('tab')
      const f = tabbing.focused()
      faults.push(...frameFaults(tabbing, columns, `${columns}x${rows} tab to ${f}`))
      const placed = K.places.get(f)
      if (placed && (placed.y < 0 || placed.y + placed.rows > rows))
        faults.push(`${columns}x${rows}: ${f} has the focus but is off screen`)
      if (seen.has(f)) break
      seen.add(f)
    }
  }
  return faults
}

export function skins(part: string) {
  const faults: string[] = []
  for (const skin of SKINS_LIST) {
    for (const scheme of ['light', 'dark'] as const) {
      for (const surface of SURFACES) {
        try {
          reset({ skin, scheme, surface }, part)
          const app = createTestApp({ ...options, columns: 120, rows: 40 })
          faults.push(...frameFaults(app, 120, `${skin} ${scheme} ${surface}`))
        } catch (e) {
          faults.push(`${skin} ${scheme} ${surface}: ${(e as Error).message}`)
        }
      }
    }
  }
  return faults
}

/**
 * BarkUI's contrast rules, on every skin, scheme and surface: the ring's edge at 3:1 off the ground
 * (0006), an input's edge at 3:1 (the control boundary), words at 4.5:1 on the ground, the primary's
 * words at 4.5:1 on the primary, danger words at 4.5:1. Then, on the part's own screen, every ring cell
 * drawn at 3:1 against what it sits on.
 */
const paletteFaults: string[] = (() => {
  const out: string[] = []
  for (const skin of SKINS_LIST)
    for (const scheme of ['light', 'dark'] as const)
      for (const surface of SURFACES) {
        const p = palette(skin, scheme, surface)
        const at = `${skin} ${scheme} ${surface}`
        const need = (name: string, a: string, b: string, min: number) => {
          const c = contrast(a, b)
          if (c < min) out.push(`${at}: ${name} ${c.toFixed(2)}:1, needs ${min}:1`)
        }
        need('ring edge on the ground', p.ringBorder, p.background, 3)
        need('ring edge on a primary fill, on the ground', p.primaryRing, p.background, 3)
        need('ring edge on its halo', p.ringBorder, p.ring, 3)
        need('input edge on the ground', p.input, p.background, 3)
        need('words on the ground', p.foreground, p.background, 4.5)
        need('primary words', p.primaryForeground, p.primary, 4.5)
        need('muted words', p.mutedForeground, p.background, 4.5)
        need('danger words', p.dangerText, p.background, 4.5)
        need('current row', p.foreground, p.muted, 4.5)
        need('row details and off badge', p.mutedForeground, p.muted, 4.5)
        need('good badge and success message', p.successText, p.successSoft, 4.5)
        need('waiting badge and warning', p.warningText, p.warningSoft, 4.5)
        need('bad badge and error', p.dangerText, p.dangerSoft, 4.5)
        need('information', p.infoText, p.infoSoft, 4.5)
      }
  return out
})()

export function contrastOf(part: string) {
  const faults = [...paletteFaults]
  // Every ring cell on screen, in all 6 skins, light and dark, on the base surface.
  for (const skin of SKINS_LIST)
    for (const scheme of ['light', 'dark'] as const) {
      reset({ skin, scheme }, part)
      const app = createTestApp({ ...options, columns: 200, rows: 60 })
      app.screen()
      const p = palette(skin, scheme, 'base')
      for (let y = 0; y < 60; y++)
        for (let x = 0; x < 200; x++) {
          const c = app.cell(x, y)
          if (
            (c.fg === p.ringBorder || c.fg === p.primaryRing) &&
            typeof c.bg === 'string' &&
            c.bg.startsWith('#') &&
            c.text.trim() &&
            c.bg !== c.fg
          ) {
            const r = contrast(c.fg, c.bg)
            // A ring cell on the primary fill is the ring inside a primary button: there the gap column
            // (the ground) stands between them, as BarkUI's 2px gap does, so the 3:1 is held to the gap.
            if (r < 3 && c.bg !== p.primary)
              faults.push(`${skin} ${scheme}: ring cell ${x},${y} at ${r.toFixed(2)}:1 on ${c.bg}`)
          }
        }
    }
  return faults
}

export function keys(part: string) {
  const script = SCRIPTS[part]
  if (!script) return ['no key script for this part yet']
  const faults: string[] = []
  for (const [columns, rows] of [
    [120, 40],
    [80, 24],
  ] as [number, number][]) {
    reset({}, part)
    const app = createTestApp({ ...options, columns, rows })
    try {
      const why = script(app, (t) => lines(app).some((l) => l.includes(t)))
      if (why) faults.push(`${columns}x${rows}: ${why}`)
    } catch (e) {
      faults.push(`${columns}x${rows}: threw ${(e as Error).message}`)
    }
  }
  return faults
}

/** The whole run: every part, every light; writes proof.json, which lights the showroom. */
export function run(only?: string) {
  const proof: {
    ranAt: string
    parts: Record<string, Record<string, { pass: boolean; detail?: string }>>
  } = {
    ranAt: new Date().toISOString(),
    parts: {},
  }
  let failed = 0
  for (const info of PARTS) {
    if (only && info.name !== only) continue
    const runs: [string, () => string[]][] = [
      ['sizes', () => sizes(info.name)],
      ['skins', () => skins(info.name)],
      ['schemes', () => skins(info.name).filter((f) => /light|dark/.test(f))],
      ['contrast', () => contrastOf(info.name)],
      ['keys', () => keys(info.name)],
    ]
    const lights: Record<string, { pass: boolean; detail?: string }> = {}
    const said: string[] = []
    for (const [light, run] of runs) {
      let faults: string[]
      try {
        faults = run()
      } catch (e) {
        faults = [`threw ${(e as Error).stack?.split('\n').slice(0, 3).join(' | ')}`]
      }
      lights[light] = { pass: faults.length === 0, detail: faults.slice(0, 3).join('; ') }
      if (faults.length) {
        failed++
        said.push(`  ${light}: ${faults.length} fault(s): ${faults.slice(0, 3).join('; ')}`)
      }
    }
    proof.parts[info.name] = lights
    console.log(
      `${said.length ? '✗' : '✓'} ${info.name}${said.length ? `\n${said.join('\n')}` : ''}`,
    )
  }
  if (!only)
    writeFileSync(join(import.meta.dirname, 'proof.json'), `${JSON.stringify(proof, null, 1)}\n`)
  console.log(failed ? `${failed} light(s) off` : 'every light on')
  process.exitCode = failed ? 1 : 0
  return failed
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) run(process.argv[2])
