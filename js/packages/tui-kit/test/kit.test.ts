// The kit's tests, run by vitest with tui's createTestApp: every part at three sizes (scrolled and
// tabbed, no knit box or panel cut by an edge), in every skin, scheme and surface, at BarkUI's
// contrast, pressed by real keys, and clicked; focus drawn in the box's own knit silhouette; and the
// generated data matching its sources.
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import { createTestApp } from 'tui'
import { describe, expect, it } from 'vitest'
import { contrastOf, keys, sizes, skins } from '../check.ts'
import { KNIT } from '../src/data/knit.ts'
import { PARTS } from '../src/data/parts.ts'
import { box, HEAVY, K } from '../src/paint.ts'
import { type Corner, CORNERS, palette } from '../src/theme.ts'
import { withKit } from '../src/kit.ts'
import { textField } from '../src/parts/text-field.ts'
import { options, reset } from '../showroom.ts'

const root = join(import.meta.dirname, '..')

describe.each(PARTS.map((p) => p.name))('%s', (name: string) => {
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

describe('mouse', () => {
  const screen = (app: ReturnType<typeof createTestApp>) =>
    (app.screen() as unknown as string[]).join('\n')

  it('a click in a text field focuses it and puts the cursor at the clicked cell', () => {
    reset({}, 'text-field')
    const app = createTestApp({ ...options, columns: 200, rows: 60 })
    const at = app.find('Twelve books for spring')
    expect(at).not.toBeNull()
    app.click(at!.x + 7, at!.y)
    app.type('X')
    expect(app.focused()).toBe('text-field-summary/control')
    expect(screen(app)).toContain('Twelve Xbooks for spring')
  })

  it('a click in a textarea puts the cursor at the clicked line and cell', () => {
    reset({}, 'textarea')
    const app = createTestApp({ ...options, columns: 200, rows: 60 })
    const at = app.find('It ships on Monday.')
    expect(at).not.toBeNull()
    app.click(at!.x + 3, at!.y)
    app.type('X')
    expect(app.focused()).toBe('textarea-message/control')
    expect(screen(app)).toContain('It Xships on Monday.')
  })
})

describe('focus', () => {
  // The owner's rule: focus takes the box's own shape. The focused box's top row is the edged knit row
  // of its corner style (design/barkui-tui.json), solid (heavy runs), in --ui-ring-border.
  it.each(CORNERS)(
    'a focused knit box draws the %s silhouette in the ring colour',
    (corner: Corner) => {
      const rect = { x: 2, y: 1, columns: 12, rows: 3 }
      const app = createTestApp({
        columns: 20,
        rows: 6,
        view: (frame) =>
          withKit(frame, { skin: 'neutral', scheme: 'light', corner }, () => {
            box(rect, { fill: null, edge: K.p.input, fg: K.p.foreground, focus: true })
          }),
      })
      app.screen()
      const t = KNIT.edged[corner]
      const top =
        t.top[0] + t.top[1].repeat(rect.columns - t.top[0].length - t.top[2].length) + t.top[2]
      const ring = palette('neutral', 'light', 'base').ringBorder
      ;[...top].forEach((g, i) => {
        const cell = app.cell(rect.x + i, rect.y)
        // The spec's glyph, or its heavy form (focus is the same line, drawn solid).
        expect([g, HEAVY[g] ?? g]).toContain(cell.text === '' ? ' ' : cell.text)
        if (g !== ' ') expect(cell.fg).toBe(ring)
      })
    },
  )
})

describe('withKit', () => {
  it('a text field inside withKit takes typing between frames (its handlers keep the frame)', () => {
    let value = ''
    const app = createTestApp({
      columns: 60,
      rows: 8,
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'dark' }, () => {
          textField(
            frame,
            { x: 1, y: 1, columns: 30, rows: 4 },
            { id: 'name', label: 'Name', value, onValueChange: (v) => (value = v) },
          )
        }),
    })
    app.press('tab')
    expect(() => app.type('Rex')).not.toThrow()
    expect(value).toBe('Rex')
    expect((app.screen() as unknown as string[]).join('\n')).toContain('Rex')
  })
})
