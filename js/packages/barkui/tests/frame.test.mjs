import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { tokensPath } from '../build/showroom.mjs'
import { checkFrame } from '../check/frame.mjs'

const css = readFileSync(tokensPath, 'utf8')

it('checks the shipped field frame on every skin, scheme, surface, depth, and adjacent muted fill', () => {
  const rows = []
  expect(checkFrame(css, (line) => rows.push(line)), rows.join('\n')).toBe(true)
  expect(rows).toEqual([expect.stringContaining('field frame (--ui-input) pass (0/432 below 3:1')])
})

it('fails when Iris dark raised uses its old field frame at depth 3', () => {
  const planted = css.replace(/(\[data-skin="iris"\][^{]*\{[^}]*?--bark-raised-input: light-dark\(hsl\([^)]*\), )hsl\([^)]*\)/, '$1hsl(242.78 2.72% 51.82%)')
  const rows = []
  expect(checkFrame(planted, (line) => rows.push(line))).toBe(false)
  expect(rows).toEqual([
    'check: field frame (--ui-input) FAIL (1/432 below 3:1, lowest 2.997667:1 at iris/dark/raised on depth 3)',
  ])
})
