// The kit's tests, run by vitest with tui's createTestApp: every part at three sizes (scrolled and
// tabbed, no box cut by an edge, no line over the width), in every skin, scheme and surface, at
// BarkUI's contrast, and pressed by real keys. The skins and part words must match their sources.
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { contrastOf, keys, sizes, skins } from '../check.ts'
import { PARTS } from '../src/data/parts.ts'

const root = join(import.meta.dirname, '..')

describe.each(PARTS.map((p) => p.name))('%s', (name) => {
  it('draws whole at 80x24, 120x40 and 200x60, scrolled top to bottom and tabbed through', () => {
    expect(sizes(name)).toEqual([])
  })
  it('draws in 6 skins, light and dark, on 4 surfaces', () => {
    expect(skins(name)).toEqual([])
  })
  it("holds BarkUI's contrast rules, and every ring cell at 3:1", () => {
    expect(contrastOf(name)).toEqual([])
  })
  it('answers its keys as BarkUI does', () => {
    expect(keys(name)).toEqual([])
  })
})

describe('tokens', () => {
  it('match api/priv/barkui/tokens.css and the parts’ part.json (no drift)', () => {
    expect(() =>
      execFileSync(process.execPath, [join(root, 'gen.mjs'), '--check'], { stdio: 'pipe' }),
    ).not.toThrow()
  })
})
