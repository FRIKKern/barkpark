// The fields of a Post, by group: the kit parts and the app's own reference, array and image inputs.
import { type Frame, type Rect, widthOf } from 'tui'
import {
  button,
  buttonSize,
  numberInput,
  switchControl,
  textarea,
  textField,
} from '@barkpark/tui-kit'
import { chips } from './blocks.ts'
import { C, over, w } from './look.ts'
import { type Doc, edit, state, toast } from './model.ts'
import { openOverlay } from './overlays.ts'

export interface FieldDef {
  id: string // the kit part id; its focus id is `${id}/control`
  h: number
  draw: (frame: Frame, r: Rect, inert: boolean) => void
}

export function boxed(
  frame: Frame,
  r: Rect,
  edge: string,
  rows: string[],
  o: { dashed?: boolean } = {},
) {
  const h = o.dashed ? '╌' : '─'
  const v = o.dashed ? '╎' : '│'
  w(frame, r.x, r.y, `┌${h.repeat(r.columns - 2)}┐`, { fg: edge })
  rows.forEach((_, i) => {
    w(frame, r.x, r.y + 1 + i, v, { fg: edge })
    w(frame, r.x + r.columns - 1, r.y + 1 + i, v, { fg: edge })
  })
  w(frame, r.x, r.y + 1 + rows.length, `└${h.repeat(r.columns - 2)}┘`, { fg: edge })
}

export let imageAt = 0
export function resetFields() {
  imageAt = 0
}
export function fieldsFor(d: Doc): FieldDef[] {
  const c = C()
  const content: FieldDef[] = [
    {
      id: 'title',
      h: 4,
      draw: (f, r, inert) =>
        textField(f, r, {
          id: 'title',
          inert,
          label: 'Title',
          placeholder: 'Untitled',
          value: d.title,
          onValueChange: (v) => edit((x) => (x.title = v)),
        }),
    },
    {
      id: 'slug',
      h: 4,
      draw: (f, r, inert) => {
        const gen = { id: 'gen', label: 'Generate', variant: 'secondary' as const }
        const gw = buttonSize(gen).columns
        textField(
          f,
          { ...r, columns: r.columns - gw - 1 },
          {
            id: 'slug',
            inert,
            label: 'Slug',
            value: d.slug,
            onValueChange: (v) => edit((x) => (x.slug = v)),
          },
        )
        button(
          f,
          { x: r.x + r.columns - gw, y: r.y + 1, columns: gw, rows: 3 },
          {
            inert,
            ...gen,
            onPress: () =>
              edit(
                (x) =>
                  (x.slug = x.title
                    .toLowerCase()
                    .replace(/[^a-z0-9]+/g, '-')
                    .replace(/^-|-$/g, '')),
              ),
          },
        )
      },
    },
    {
      id: 'excerpt',
      h: 6,
      draw: (f, r, inert) =>
        textarea(f, r, {
          id: 'excerpt',
          inert,
          label: 'Excerpt',
          lines: 3,
          value: d.excerpt,
          onValueChange: (v) => edit((x) => (x.excerpt = v)),
        }),
    },
    {
      id: 'author',
      h: 4,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Author', { bold: true })
        const b = { x: r.x, y: r.y + 1, columns: r.columns, rows: 3 }
        boxed(f, b, f.focused === 'author/group' ? c.p.ringBorder : c.p.input, [''])
        w(f, r.x + 2, r.y + 2, d.author ? `◉ ${d.author}` : 'Select…', {
          fg: d.author ? c.ink : c.quiet,
        })
        if (d.author) w(f, r.x + 5 + widthOf(d.author), r.y + 2, 'Author', { fg: c.quiet })
        const on = f.focused === 'author/group'
        if (on) w(f, r.x + r.columns - 14, r.y + 2, ' enter: pick ', { bg: c.focusRow, bold: true })
        chips(
          f,
          b,
          {
            id: 'author',
            label: 'Author',
            items: [{ value: 'pick', label: 'pick' }],
            value: 'pick',
            onValueChange: () => openOverlay('author'),
          },
          (chip) => chip(b, 'pick'),
        )
      },
    },
    {
      id: 'categories',
      h: 6,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Categories', { bold: true })
        boxed(f, { x: r.x, y: r.y + 1, columns: r.columns, rows: 4 }, c.line, ['', ''])
        ;['News', 'Guide'].forEach((t, i) => {
          w(f, r.x + 2, r.y + 2 + i, '⠿', { fg: c.quiet })
          w(f, r.x + 4, r.y + 2 + i, t)
          w(f, r.x + r.columns - 4, r.y + 2 + i, '⋯', { fg: c.quiet })
        })
        const add = { x: r.x + 1, y: r.y + 5, columns: 12, rows: 1 }
        const on = f.focused === 'cat-add/group'
        w(f, add.x, add.y, ' + Add item ', {
          bg: on ? c.ink : over(f, add) ? c.hover : c.chip,
          fg: on ? c.ground : c.ink,
          bold: on,
        })
        chips(
          f,
          add,
          {
            id: 'cat-add',
            label: 'Add item',
            items: [{ value: 'add', label: 'add' }],
            value: 'add',
            onValueChange: () => toast('Add item: the category picker comes next'),
          },
          (chip) => chip(add, 'add'),
        )
      },
    },
    {
      id: 'image',
      h: 4,
      draw: (f, r) => {
        w(f, r.x, r.y, 'Main image', { bold: true })
        boxed(f, { x: r.x, y: r.y + 1, columns: r.columns, rows: 3 }, c.p.input, [''], {
          dashed: true,
        })
        w(f, r.x + 2, r.y + 2, '▨  Drag or paste image here', { fg: c.quiet })
        const up = { x: r.x + r.columns - 20, y: r.y + 2, columns: 10, rows: 1 }
        const sel = { x: r.x + r.columns - 9, y: r.y + 2, columns: 8, rows: 1 }
        const on = f.focused === 'image/group'
        const at = imageAt
        w(f, up.x, up.y, ' ⇪ Upload ', {
          bg: on && at === 0 ? c.ink : over(f, up) ? c.hover : c.chip,
          fg: on && at === 0 ? c.ground : c.ink,
        })
        w(f, sel.x, sel.y, ' Select ', {
          bg: on && at === 1 ? c.ink : over(f, sel) ? c.hover : c.chip,
          fg: on && at === 1 ? c.ground : c.ink,
        })
        chips(
          f,
          { x: up.x, y: up.y, columns: 19, rows: 1 },
          {
            id: 'image',
            label: 'Main image',
            items: [
              { value: 'up', label: 'Upload' },
              { value: 'sel', label: 'Select' },
            ],
            value: at === 0 ? 'up' : 'sel',
            onValueChange: (v) => {
              imageAt = v === 'up' ? 0 : 1
            },
          },
          (chip) => (chip(up, 'up'), chip(sel, 'sel')),
        )
        if (on) w(f, r.x + 2, r.y + 2, '▨  enter: open; ←→: choose   ', { fg: c.ink })
      },
    },
    {
      id: 'body',
      h: 7,
      draw: (f, r, inert) => {
        w(f, r.x, r.y, 'Body', { bold: true })
        w(f, r.x + 6, r.y, 'Normal ⌄  B  I  U  ‹›  ⛓  •  1.', { fg: c.quiet })
        textarea(
          f,
          { ...r, y: r.y + 1, rows: r.rows - 1 },
          {
            id: 'body',
            inert,
            lines: 4,
            value: d.body,
            onValueChange: (v) => edit((x) => (x.body = v)),
          },
        )
      },
    },
  ]
  const meta: FieldDef[] = [
    {
      id: 'featured',
      h: 2,
      draw: (f, r, inert) => {
        w(f, r.x, r.y, 'Featured', { bold: true })
        switchControl(
          f,
          { x: r.x, y: r.y + 1, columns: 7, rows: 1 },
          {
            id: 'featured',
            inert,
            checked: d.featured,
            onCheckedChange: (v) => edit((x) => (x.featured = v)),
          },
        )
      },
    },
    {
      id: 'rating',
      h: 4,
      draw: (f, r, inert) =>
        numberInput(
          f,
          { ...r, columns: Math.min(r.columns, 30) },
          {
            id: 'rating',
            inert,
            label: 'Rating',
            value: d.rating,
            min: 0,
            max: 5,
            onValueChange: (v) => edit((x) => (x.rating = v)),
          },
        ),
    },
  ]
  return state.group === 'content' ? content : state.group === 'meta' ? meta : [...content, ...meta]
}
