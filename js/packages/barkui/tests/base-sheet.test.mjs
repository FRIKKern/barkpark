// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { expect, it } from 'vitest'
import { contrast, hslToHex } from '../../../../design/derive.mjs'

const generator = fileURLToPath(new URL('../build/base-sheet.mjs', import.meta.url))
const readSheet = () => readFileSync(new URL('../base-sheet/barkui.css', import.meta.url), 'utf8')
const source = readFileSync(
  new URL('../../../../api/priv/barkui/tokens.css', import.meta.url),
  'utf8',
)
const themes = ['evergreen', 'charple', 'ember', 'fjord', 'iris']
const reset = () => readSheet().split('/* Barkifact element defaults */')[1]

it('checks that the committed sheet matches the generator', () => {
  const result = spawnSync(process.execPath, [generator, '--check'], { encoding: 'utf8' })
  expect(result.stderr).toBe('')
  expect(result.status).toBe(0)
})

it('ships every Bark token declaration with the five theme selectors', () => {
  const sheet = readSheet()
  const barkTokens = (css) => css.match(/^\s*--bark-[\w-]+:[^;]+;/gm) ?? []
  expect(barkTokens(source).length).toBeGreaterThan(1000)
  expect(barkTokens(sheet).slice(0, barkTokens(source).length)).toEqual(barkTokens(source))
  for (const theme of themes) {
    expect(sheet).toMatch(
      new RegExp(`\\[data-theme="${theme}"\\]\\s*\\{\\s*--bark-base-background: light-dark\\(`),
    )
  }
  for (const mode of ['light', 'dark']) {
    expect(sheet).toContain(`@media (prefers-color-scheme: ${mode})`)
    expect(sheet).toMatch(new RegExp(`\\[data-theme="${mode}"\\]\\s*\\{\\s*color-scheme: ${mode}`))
  }
  expect(sheet).toContain('@media (prefers-contrast: more)')
  expect(sheet).toMatch(/\[data-contrast="more"\][^{]*\{\s*--bark-artifact-edge:/)
})

it('uses square stairs and token colours without bars or underlines', () => {
  const css = reset()
  expect(css).toMatch(/--bark-knit:\s*polygon\(/)
  expect(css).toContain('clip-path: var(--bark-knit)')
  expect(css.match(/\bborder-radius\s*:\s*([^;]+);/g)).toEqual(['border-radius: 0;'])
  expect(css).not.toMatch(
    /\b(?:red|crimson|tomato|firebrick|maroon)\b|#[\da-f]{3,8}\b|\b(?:hsla?|rgba?|oklch)\(|--[\w-]*(?:danger|destructive)/i,
  )
  expect(css).not.toMatch(/text-decoration[^;]*underline|border-inline-start\s*:/)
})

it('keeps a visible focus ring with space between the ring and the control', () => {
  expect(reset()).toMatch(
    /:focus-visible\s*\{[^}]*outline:\s*2px solid [^;]+;[^}]*outline-offset:\s*3px;/,
  )
  expect(reset()).toMatch(/:not\(:focus-visible\)\s*\{[^}]*clip-path:\s*var\(--bark-knit\)/)
})

it.each(['neutral', ...themes])(
  'keeps text at AAA contrast in %s in both colour schemes',
  (theme) => {
    const [, block] = readSheet().match(new RegExp(`\\[data-skin="${theme}"\\][^{]*\\{([^}]+)\\}`))
    const colours = new Map(
      [...block.matchAll(/--bark-([\w-]+): light-dark\(hsl\(([^)]+)\), hsl\(([^)]+)\)\);/g)].map(
        ([, token, light, dark]) => [token, [hslToHex(light), hslToHex(dark)]],
      ),
    )
    // More Contrast changes the borders while keeping these ink and fill pairs.
    for (const [ink, fill] of [
      ['base-foreground', 'base-background'],
      ['raised-foreground', 'raised-background'],
      ['sunken-foreground', 'sunken-background'],
      ['base-foreground', 'base-selected'],
      ['base-foreground', 'base-highlight'],
    ]) {
      for (const [index, scheme] of ['light', 'dark'].entries()) {
        expect(
          contrast(colours.get(ink)[index], colours.get(fill)[index]),
          `${ink} on ${fill} in ${scheme}`,
        ).toBeGreaterThanOrEqual(7)
      }
    }
  },
)
