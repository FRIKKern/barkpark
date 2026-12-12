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
import { drawLine } from '../src/field.ts'
import { box, HEAVY, K, put, ringAround } from '../src/paint.ts'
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

  it('a click in a long value puts the cursor where the value was drawn, not where it scrolls to', () => {
    reset({}, 'text-field')
    const app = createTestApp({ ...options, columns: 200, rows: 60 })
    for (let i = 0; i < 6 && !app.focused().startsWith('text-field-title/'); i++) app.press('tab')
    app.type('a'.repeat(40))
    app.press('tab') // leave it: unfocused, the line is drawn from its start
    const at = app.find('aaaaaaaaaa')
    expect(at).not.toBeNull()
    app.click(at!.x + 4, at!.y)
    app.type('X')
    expect(app.focused()).toBe('text-field-title/control')
    expect(screen(app)).toContain('aaaaXaaaa')
  })

  it('a click in the left padding of a scrolled field puts the cursor at the first visible cell', () => {
    const initial = '0123456789'.repeat(4)
    let value = initial
    const rect = { x: 2, y: 1, columns: 14, rows: 3 }
    const app = createTestApp({
      columns: 20,
      rows: 6,
      mouse: true,
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'light' }, () => {
          textField(frame, rect, { id: 'name', value, onValueChange: (v) => (value = v) })
        }),
    })
    app.press('tab')
    expect(app.cell(rect.x + 3, rect.y + 1).text).toBe('3')
    app.click(rect.x + 2, rect.y + 1)
    app.type('X')
    expect(value).toBe(initial.slice(0, 33) + 'X' + initial.slice(33))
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

describe('drawLine', () => {
  it('reports a scroll start of zero when the value is empty', () => {
    let start = 9
    const app = createTestApp({
      columns: 20,
      rows: 6,
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'light' }, () => {
          drawLine(
            { x: 2, y: 1, columns: 14, rows: 3 },
            2,
            { value: '', cursor: 0 },
            {
              placeholder: 'Name',
              fg: K.p.foreground,
              bg: K.p.background,
              focused: true,
              drawn: (column) => (start = column),
            },
          )
        }),
    })
    expect(app.find('Name')).not.toBeNull()
    expect(start).toBe(0)
  })
})

describe('narrow round corners', () => {
  it.each([0, 1, 2, 3, 4, 5])('keeps a %i-column box within its columns', (columns) => {
    const rect = { x: 2, y: 1, columns, rows: 3 }
    const app = createTestApp({
      columns: 12,
      rows: 17,
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'light', corner: 'round' }, () => {
          const { primary, primaryForeground, input, dangerText, foreground } = K.p
          const filled = { fill: primary, edge: primary, fg: primaryForeground }
          const edged = { fill: null, edge: input, fg: foreground }
          const looks = [
            filled,
            edged,
            { ...filled, focus: true },
            { ...edged, edge: dangerText, focus: true },
          ]
          looks.forEach((look, i) => {
            const r = { ...rect, y: rect.y + 4 * i }
            for (let y = r.y; y < r.y + r.rows; y++) {
              put(r.x - 1, y, 'L', {})
              put(r.x + columns, y, 'R', {})
            }
            box(r, look)
          })
        }),
    })
    app.screen()
    for (let i = 0; i < 4; i++) {
      const top = rect.y + 4 * i
      for (let y = top; y < top + rect.rows; y++) {
        expect(app.cell(rect.x - 1, y).text).toBe('L')
        expect(app.cell(rect.x + columns, y).text).toBe('R')
      }
    }
  })

  it('fits the caps of an outer ring around a one-column target', () => {
    const rect = { x: 3, y: 2, columns: 1, rows: 1 }
    const app = createTestApp({
      columns: 12,
      rows: 6,
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'light', corner: 'round' }, () => {
          for (const y of [rect.y - 1, rect.y + rect.rows]) {
            put(rect.x - 2, y, 'L', {})
            put(rect.x + rect.columns + 1, y, 'R', {})
          }
          ringAround(rect)
        }),
    })
    app.screen()
    const cells = (y: number) =>
      Array.from({ length: 5 }, (_, i) => app.cell(rect.x - 2 + i, y).text).join('')
    expect(cells(rect.y - 1)).toBe('L▄━▄R')
    expect(cells(rect.y + rect.rows)).toBe('L▀━▀R')
  })
})

describe('focus', () => {
  // The owner's rule: focus takes the box's own shape. Every row of a focused box is the edged knit
  // row of its corner style (design/barkui-tui.json) drawn solid: each line glyph in its heavy form,
  // in --ui-ring-border, over an edged box and over a filled one alike.
  const rowOf = (k: readonly [string, string, string], w: number) =>
    k[0] + k[1].repeat(w - k[0].length - k[2].length) + k[2]
  const solid = (g: string) => HEAVY[g] ?? g
  for (const filled of [false, true]) {
    it.each(CORNERS)(
      `a focused ${filled ? 'filled' : 'edged'} box draws the %s silhouette solid in the ring colour`,
      (corner: Corner) => {
        const rect = { x: 2, y: 1, columns: 12, rows: 3 }
        const app = createTestApp({
          columns: 20,
          rows: 6,
          view: (frame) =>
            withKit(frame, { skin: 'neutral', scheme: 'light', corner }, () => {
              const look = filled
                ? { fill: K.p.primary, edge: K.p.primary, fg: K.p.primaryForeground, focus: true }
                : { fill: null, edge: K.p.input, fg: K.p.foreground, focus: true }
              box(rect, look)
            }),
        })
        app.screen()
        const t = KNIT.edged[corner]
        // On a primary fill the ring is --bark-primary-ring, as base.css draws it there.
        const pal = palette('neutral', 'light', 'base')
        const ring = filled ? pal.primaryRing : pal.ringBorder
        const ground = pal.background
        const expectRow = (y: number, row: string) =>
          [...row].forEach((g, i) => {
            const cell = app.cell(rect.x + i, y)
            expect(cell.text === '' ? ' ' : cell.text).toBe(solid(g))
            if (g !== ' ') expect(cell.fg).toBe(ring)
          })
        expectRow(rect.y, rowOf(t.top, rect.columns))
        expectRow(rect.y + 2, rowOf(t.bottom, rect.columns))
        for (const [i, g] of [
          [0, t.side[0]],
          [rect.columns - 1, t.side[1]],
        ] as const) {
          const cell = app.cell(rect.x + i, rect.y + 1)
          expect(cell.text).toBe(solid(g))
          expect(cell.fg).toBe(ring)
          expect(cell.bg).toBe(ground)
        }
      },
    )
  }
})

describe('withKit', () => {
  it("a second app's handlers act on its own palette, not the first app's", () => {
    const first = createTestApp({
      columns: 20,
      rows: 4,
      view: (frame) => withKit(frame, { skin: 'fjord', scheme: 'light' }, () => {}),
    })
    first.screen()
    let value = ''
    const second = createTestApp({
      columns: 60,
      rows: 8,
      view: (frame) =>
        withKit(frame, { skin: 'ember', scheme: 'dark' }, () => {
          textField(
            frame,
            { x: 1, y: 1, columns: 30, rows: 4 },
            { id: 'name', label: 'Name', value, onValueChange: (v) => (value = v) },
          )
        }),
    })
    second.press('tab')
    second.type('Rex')
    second.type('!')
    expect(value).toBe('Rex!')
    expect(K.p).toBe(palette('ember', 'dark', 'base'))
  })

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
