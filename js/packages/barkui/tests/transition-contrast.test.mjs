import { expect, it } from 'vitest'
import { contrastFromLuminance } from '../../../../design/derive.mjs'
import { backgroundOf, colour, contrastDip, flatten, readRules, transitionFindings, transitionsOf } from './transition-contrast.mjs'

const transition = (value) => transitionsOf([['transition', value]])

it('reads the last background declaration and treats all as a transition target', () => {
  const [rule, reset] = readRules(`
    a { background: red; background-color: blue; all: unset; transition: all 120ms }
    b { all: initial }
  `)
  expect(backgroundOf(rule.declarations)).toBe('blue')
  expect(backgroundOf(reset.declarations)).toBeUndefined()
  expect(backgroundOf([['background-color', 'red'], ['background', 'blue']])).toBe('blue')
  expect(transitionsOf(rule.declarations)).toEqual({ color: '120 0 ease', 'background-color': '120 0 ease' })
})

it('reads transition shorthand and longhands on the destination style', () => {
  expect(transition('none')).toEqual({})
  expect(transition('background-color 120ms ease-out, border-color 120ms ease-out, color 120ms ease-out'))
    .toEqual({ color: '120 0 ease-out', 'background-color': '120 0 ease-out' })
  expect(transition('background 0.2s cubic-bezier(0.2, 0, 0, 1)')).toEqual({ 'background-color': '200 0 cubic-bezier(0.2, 0, 0, 1)' })
  expect(transition('all 0s, color 80ms')).toEqual({ color: '80 0 ease' })
  expect(transitionsOf([
    ['transition', 'none'],
    ['transition-property', 'color, background, border-color'],
    ['transition-duration', '120ms, 0.2s'],
    ['transition-timing-function', 'ease-out'],
  ])).toEqual({ color: '120 0 ease-out', 'background-color': '200 0 ease-out' })
  expect(transitionsOf([['transition', 'var(--fade)']], {
    '--fade': 'color 120ms ease-out, background-color 120ms ease-out',
  })).toEqual({ color: '120 0 ease-out', 'background-color': '120 0 ease-out' })
  expect(transitionsOf([['transition-property', 'color'], ['transition-duration', '120ms'], ['transition', 'none']])).toEqual({})
})

it('rejects a nested longhand, a variable shorthand and timings without an explicit target', () => {
  const found = flatten(readRules(`
    a { transition: border-color 120ms; &:hover { transition-property: color; transition-duration: 120ms } }
    b { transition: var(--fade); }
    c { transition-duration: 120ms; }
    d { transition-property: border-color; transition-duration: 120ms; }
    e { & svg { width: 1rem } transition: stroke 120ms }
  `)).flatMap(transitionFindings)
  expect(found).toEqual([
    'a &:hover { transition-property: color }', 'a &:hover { transition-duration: 120ms }',
    'b { transition: var(--fade) }', 'c { transition-duration: 120ms }', 'e { transition: stroke 120ms }',
  ])
})

const grey = (value) => colour([value, value, value])

it('rejects a low-contrast transition between readable colours and accepts a readable transition', () => {
  const ground = grey(0)
  const red = { ink: colour([1, 0, 0]), ground }
  const green = { ink: colour([0, 0.6, 0]), ground }
  for (const { ink } of [red, green]) expect(contrastFromLuminance(ink.luminance, ground.luminance)).toBeGreaterThanOrEqual(4.5)
  expect(contrastDip(green, red, {}, 3)).toBeUndefined()
  expect(contrastDip(red, green, {}, 3)).toBeUndefined()
  expect(contrastDip(red, green, transition('color 1s'), 3)).toBeCloseTo(2.96)
  expect(contrastDip(red, green, transition('color 1s'), 2)).toBeUndefined()
  const synced = transition('color 1s, background-color 1s')
  expect(contrastDip(red, green, synced, 4.5).toFixed(2)).toBe('2.96')

  const darkFill = { ink: grey(0.75), ground }
  const lightFill = { ink: grey(1), ground: grey(0.35) }
  expect(contrastDip(darkFill, lightFill, synced, 4.5)).toBeUndefined()
  expect(contrastDip(darkFill, lightFill, transition('color 2s, background-color 1s'), 4.5)).toBeLessThan(4.5)
})

it('finds where label and fill cross even when only one colour animates', () => {
  const lightLabel = { ink: grey(1), ground: grey(0) }
  const darkLabel = { ink: grey(0), ground: grey(1) }
  expect(contrastDip(lightLabel, darkLabel, {}, 4.5)).toBeUndefined()
  expect(contrastDip(lightLabel, darkLabel, transition('color 1s, background-color 1s'), 4.5)).toBe(1)
  expect(contrastDip(lightLabel, darkLabel, transition('background-color 1s'), 4.5)).toBe(1)
})
