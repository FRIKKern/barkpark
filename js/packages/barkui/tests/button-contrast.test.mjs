import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { contrast } from '../../../../design/derive.mjs'
import { paint } from '../../../../design/emit/barkui-states.mjs'
import { SURFACES } from '../build/page.mjs'
import { skinNames, tokensPath } from '../build/showroom.mjs'
import { textBlocks } from '../check/sheet-text.mjs'
import { splitList } from '../check/selectors.mjs'

const css = readFileSync(new URL('../parts/button/part.css', import.meta.url), 'utf8')
const tokens = readFileSync(tokensPath, 'utf8')
const button = textBlocks(css).find(({ prelude }) => prelude === '[data-slot="button"]')
const sheet = textBlocks(tokens)

function declarations({ body }) {
  const own = body.replace(/\/\*[^]*?\*\//g, '').split('{', 1)[0]
  return Object.fromEntries([...own.matchAll(/^\s*([\w-]+):\s*([^;]+);/gm)].map(([, name, value]) => [name, value.trim()]))
}

const buttonRule = (selector) => declarations(button.blocks.find(({ prelude }) => prelude === selector))
const rest = declarations(button)
const ghost = buttonRule('&[data-variant="ghost"]')
const hover = buttonRule('&:hover:not([data-disabled])')
const pressed = buttonRule('&:active:not([data-disabled], [data-pending])')
const disabled = buttonRule('&[data-disabled]')
const disabledGhost = buttonRule('&[data-variant="ghost"][data-disabled]')

const tokenRule = (selector) => declarations(sheet.find(({ prelude }) => splitList(prelude).includes(selector)))
const views = skinNames(tokens).flatMap((skin) =>
  SURFACES.flatMap((surface) => ['light', 'dark'].map((mode) => ({ skin, surface, mode }))),
)

function colours(skin, surface, mode, properties) {
  const vars = { ...tokenRule(`[data-skin="${skin}"]`), ...tokenRule(`[data-surface="${surface}"]`), ...properties }
  function resolve(value) {
    if (value === 'transparent') return resolve(vars['--ui-background'])
    const ref = /^var\((--[\w-]+)\)$/.exec(value)
    if (ref) return resolve(vars[ref[1]])
    const pair = /^light-dark\((hsl\([^)]*\)), (hsl\([^)]*\))\)$/.exec(value)
    if (!pair) throw new Error(`Cannot read button colour ${value} in ${skin}/${mode}/${surface}`)
    return paint(pair[mode === 'light' ? 1 : 2])
  }
  return { ink: resolve(properties.color), ground: resolve(properties.background) }
}

it('keeps secondary and quiet button words at 4.5:1 on every skin and surface in both schemes', () => {
  const failures = []
  const looks = [
    { variant: 'secondary', idle: rest, off: disabled },
    { variant: 'quiet', idle: { ...rest, ...ghost }, off: { ...disabled, ...disabledGhost } },
  ]
  for (const { variant, idle, off } of looks) {
    const states = {
      rest: idle,
      hover: { ...idle, ...hover },
      pressed: { ...idle, ...hover, ...pressed },
      disabled: { ...idle, ...off },
    }
    for (const [state, props] of Object.entries(states)) {
      for (const { skin, surface, mode } of views) {
        const { ink, ground } = colours(skin, surface, mode, props)
        const ratio = contrast(ink, ground)
        if (ratio < 4.5) failures.push(`${skin}/${mode}/${surface} ${variant} ${state}: ${ratio.toFixed(2)}:1`)
      }
    }
  }
  expect(failures).toEqual([])
})

it('switches the secondary and quiet button colours together when the scheme changes', () => {
  const quiet = { ...rest, ...ghost }
  const dark = colours('evergreen', 'base', 'dark', quiet)
  const light = colours('evergreen', 'base', 'light', quiet)
  const previousInkOnNewGround = contrast(dark.ink, light.ground).toFixed(2)
  expect(quiet.transition, `Quiet text left in the dark scheme on the light surface reads at ${previousInkOnNewGround}:1`).toBe('none')
  expect(rest.transition, 'Secondary text and fill cross in luminance if both animate between schemes').toBe('none')
})
