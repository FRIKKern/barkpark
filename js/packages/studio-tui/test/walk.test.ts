// The usability walks (CONTRACT.md): the eight jobs a new user does, each by keyboard alone and by
// mouse alone, at 120x40 and 80x24, plus a hit-test that every visible control takes a click.
import { describe, expect, it } from 'vitest'
import { state } from '../src/studio.ts'
import { start, Steps, WALKS } from '../src/walk.ts'

for (const [columns, rows] of [
  [120, 40],
  [80, 24],
] as const) {
  describe(`walks at ${columns}x${rows}`, () => {
    for (const walk of WALKS) {
      it(`${walk.job}, ${walk.mode} only`, () => {
        const app = start(columns, rows)
        const steps = new Steps(app)
        walk.run(steps)
        app.advance(800)
        expect(walk.done(app), `not done; focus ${app.frame.focused}`).toBe(true)
        // A walk that grows past this many steps has lost a shortcut or a click target.
        expect(steps.n).toBeLessThanOrEqual(8)
      })
    }
  })
}

// Every control a person sees has a mouse target under it: a region narrower than the screen.
const CONTROLS = [
  'Content',
  'Post',
  'Author',
  'Fixture post 11',
  'Search list',
  '+',
  'Barkpark Studio',
  'Structure',
  'Dashboard',
  'Vision',
  'Drafts',
  'Editor',
  'JSON',
  'All fields',
  'Meta',
  'Used on 2 pages',
  'Site settings',
  'Generate',
  'Upload',
  'Select',
  'Add item',
  '⋯',
  '✕',
  '?',
]
describe('hit-test at 200x60', () => {
  for (const label of CONTROLS) {
    it(`"${label}" takes a click`, () => {
      const app = start(200, 60)
      app.type('post 10')
      app.press('enter')
      app.press('escape')
      app.press('escape')
      expect(state.open).toBe('post-10')
      const at = app.find(label)
      expect(at, `"${label}" is on screen`).not.toBeNull()
      const regions = (
        app.frame as unknown as {
          regions: { rect: { x: number; y: number; columns: number; rows: number } }[]
        }
      ).regions
      const covered = regions.some(
        (r) =>
          at!.x >= r.rect.x &&
          at!.x < r.rect.x + r.rect.columns &&
          at!.y >= r.rect.y &&
          at!.y < r.rect.y + r.rect.rows &&
          r.rect.columns < 200,
      )
      expect(covered).toBe(true)
    })
  }
})
