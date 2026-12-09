import { expect, it, vi } from 'vitest'
import { capture } from '../check/capture.mjs'

it.each([
  ['a fractional width', { x: 108, y: 208, w: 40.25, h: 40 }],
  ['a fractional height', { x: 108, y: 208, w: 40, h: 40.25 }],
  ['a fractional height past the view with a fixed box', { x: 108, y: 208, w: 40, h: 640.25 }],
  ['a fractional left edge past the view with a fixed box', { x: 380.5, y: 208, w: 80, h: 40 }],
  ['a fractional top edge past the view with a fixed box', { x: 108, y: 790.5, w: 40, h: 80 }],
])('takes a clip with %s on the full page', async (_, clip) => {
  const world = vi.fn(async (_read, arg) => {
    if (arg === clip) return true // There is a fixed box in the clip.
    if (arg?.[0] === clip) throw new Error('the capture tried to take shots in pieces of the view')
    return null // The page stayed at its scroll during the shot.
  })
    .mockResolvedValueOnce(undefined) // At rest before the capture.
    .mockResolvedValueOnce([100, 200, 100, 200, 320, 640, 1, true, 500, 900])
  const shot = Buffer.from('the shot')
  const screenshot = vi.fn().mockResolvedValue(shot)

  expect(await capture({ screenshot }, world, clip)).toBe(shot.toString('base64'))
  expect(screenshot.mock.calls).toEqual([[{
    clip: { x: clip.x, y: clip.y, width: clip.w, height: clip.h },
    fullPage: true,
    scale: 'device',
    caret: 'initial',
    timeout: 0,
  }]])
})

it.each([
  ['width', 0.25, 40],
  ['height', 40, 0.25],
])('refuses a clip with a %s under one CSS pixel by name', async (_, w, h) => {
  const world = vi.fn()
    .mockResolvedValueOnce(undefined)
    .mockResolvedValueOnce([100, 200, 100, 200, 320, 640, 1, true])
    .mockResolvedValue(null)
  const screenshot = vi.fn().mockResolvedValue(Buffer.from('the shot'))

  await expect(capture({ screenshot }, world, { x: 108, y: 208, w, h })).rejects.toThrow(
    `the check could not read (not a fault of the part): the capture clip is ${w} by ${h} CSS pixels`,
  )
  expect(screenshot).not.toHaveBeenCalled()
})

it.each([
  ['right', { x: 499.75, y: 20, w: 1.5, h: 40 }, 0.25, 40],
  ['bottom', { x: 20, y: 499.75, w: 40, h: 1.5 }, 40, 0.25],
  ['left', { x: -1.25, y: 20, w: 1.5, h: 40 }, 0.25, 40],
  ['top', { x: 20, y: -1.25, w: 40, h: 1.5 }, 40, 0.25],
  ['entirely outside the page', { x: 501, y: 20, w: 1.5, h: 40 }, 0, 40],
])('refuses a clip with less than one CSS pixel inside the page at %s', async (_, clip, w, h) => {
  const world = vi.fn()
    .mockResolvedValueOnce(undefined)
    .mockResolvedValueOnce([0, 0, 0, 0, 320, 200, 1, false, 500, 500])
    .mockResolvedValue(null)
  const screenshot = vi.fn().mockResolvedValue(Buffer.from('the shot'))

  await expect(capture({ screenshot }, world, clip)).rejects.toThrow(
    `the check could not read (not a fault of the part): the capture is ${w} by ${h} CSS pixels inside the page. Each side must be at least one CSS pixel`,
  )
  expect(screenshot).not.toHaveBeenCalled()
})

it.each([
  ['x', 'left edge'], ['y', 'top edge'], ['w', 'width'], ['h', 'height'],
].flatMap(([key, name]) => [NaN, Infinity, -Infinity].map((value) => [key, name, value])))(
  'refuses a clip with %s (%s) set to %s before taking a shot',
  async (key, name, value) => {
    const world = vi.fn()
      .mockResolvedValueOnce(undefined)
      .mockResolvedValueOnce([0, 0, 0, 0, 320, 200, 1, false, 500, 500])
      .mockResolvedValue(null)
    const screenshot = vi.fn().mockResolvedValue(Buffer.from('the shot'))

    await expect(capture({ screenshot }, world, { x: 20, y: 20, w: 40, h: 40, [key]: value })).rejects.toThrow(
      `the check could not read (not a fault of the part): the capture's ${name} is ${value}. It must be a finite number`,
    )
    expect(screenshot).not.toHaveBeenCalled()
  },
)
