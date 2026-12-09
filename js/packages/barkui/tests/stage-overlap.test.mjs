import { describe, expect, it } from 'vitest'
import { paintedOver, TOLERANCE } from '../check/stage-overlap.mjs'

// A shot of w by h pixels, every pixel `rgb`, as readPng gives it.
const shot = (w, h, rgb, bpp = 3) => {
  const px = Buffer.alloc(w * h * bpp)
  for (let i = 0; i < w * h; i++) for (let c = 0; c < bpp; c++) px[i * bpp + c] = c < 3 ? rgb[c] : 255
  return { w, h, bpp, px }
}
const set = (s, x, y, rgb) => rgb.forEach((v, c) => (s.px[(y * s.w + x) * s.bpp + c] = v))

describe('paint from another stage', () => {
  it('reads no paint where the shots match, or where edges move by raster noise alone', () => {
    const white = shot(40, 20, [255, 255, 255])
    expect(paintedOver(white, shot(40, 20, [255, 255, 255]))).toBe(null)
    // Measured on the showroom: taking the other stages' paint out moves the part's own glyph edges and rounded
    // corners by 1 to 3 of 255.
    const noisy = shot(40, 20, [255, 255, 255])
    for (let x = 0; x < 40; x++) set(noisy, x, 7, [252, 253, 254])
    expect(paintedOver(white, noisy)).toBe(null)
    expect(paintedOver(white, (set(noisy, 3, 3, [255 - TOLERANCE, 255, 255]), noisy))).toBe(null)
  })

  it('reads paint as faint as the design\'s faintest shadow, and names how much, how far and where', () => {
    // --ui-shadow's 6% black over white: 15 of 255.
    const tint = shot(40, 20, [255, 255, 255])
    for (let x = 10; x < 30; x++) for (let y = 4; y < 6; y++) set(tint, x, y, [240, 240, 240])
    expect(paintedOver(shot(40, 20, [255, 255, 255]), tint)).toEqual({ count: 40, most: 15, box: [10, 4, 29, 5] })
    // One pixel just past the tolerance, in any channel, is paint.
    const one = shot(40, 20, [20, 20, 20], 4)
    set(one, 39, 19, [20, 20, 20 + TOLERANCE + 1])
    expect(paintedOver(shot(40, 20, [20, 20, 20], 4), one)).toEqual({ count: 1, most: TOLERANCE + 1, box: [39, 19, 39, 19] })
  })

  it('reads two shots of different sizes as painted over everywhere, never as equal', () => {
    expect(paintedOver(shot(4, 2, [0, 0, 0]), shot(4, 3, [0, 0, 0]))).toEqual({ count: 8, most: 255, box: [0, 0, 3, 1] })
  })
})
