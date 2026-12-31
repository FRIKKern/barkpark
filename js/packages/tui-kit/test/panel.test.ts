import { createTestApp } from 'tui'
import { createAgent } from 'tui/agent'
import { expect, it } from 'vitest'
import {
  emptyState,
  emptyStateSize,
  listRowItem,
  listRowSize,
  messageBox,
  messageBoxSize,
  statusBadge,
  statusBadgeSize,
  withKit,
} from '../src/index.ts'
import { BADGE_GLYPHS, badgeLook } from '../src/parts/status-badge.ts'
import { MESSAGE_GLYPHS, messageLook } from '../src/parts/message-box.ts'

it('loading agents see a status without busy', () => {
  const app = createTestApp({
    view: (frame) =>
      withKit(frame, { skin: 'neutral', scheme: 'light' }, () =>
        emptyState(frame, frame.rect, { id: 'load', state: 'loading', text: 'Loading' }),
      ),
  })
  const [loading] = createAgent(app).snapshot().components
  expect(loading.state.role).toBe('status')
  expect(loading.state).not.toHaveProperty('busy')
})

it('tones keep their glyphs', () => {
  expect(BADGE_GLYPHS).toEqual({ success: '✓', warning: '◠', danger: '!', off: '─' })
  expect(MESSAGE_GLYPHS).toEqual({ info: 'i', success: '✓', warning: '▲', danger: '!' })
})

it('agents read each message tone and only danger is an alert', () => {
  for (const tone of ['info', 'success', 'warning', 'danger'] as const) {
    const app = createTestApp({
      view: (frame) =>
        withKit(frame, { skin: 'neutral', scheme: 'light' }, () =>
          messageBox(frame, frame.rect, { id: 'note', title: 'Note', tone }),
        ),
    })
    const [note] = createAgent(app).snapshot().components
    expect(note.state).toMatchObject({ tone, role: tone === 'danger' ? 'alert' : 'status' })
  }
})

it('unknown tones fail explicitly', () => {
  expect(() => badgeLook('unknown' as never)).toThrow(/unknown.*tone/i)
  expect(() => messageLook('unknown' as never)).toThrow(/unknown.*tone/i)
})

it('a long badge keeps every letter and both ends inside its columns', () => {
  const props = { id: 'badge', label: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', tone: 'danger' as const }
  const size = statusBadgeSize(props, 12)
  expect(size).toEqual({ columns: 12, rows: 4 })
  const app = createTestApp({
    ...size,
    view: (frame) =>
      withKit(frame, { skin: 'neutral', scheme: 'light' }, () =>
        statusBadge(frame, frame.rect, props),
      ),
  })
  expect(createAgent(app).snapshot().components[0].state.tone).toBe('danger')
  const lines = app.screen() as unknown as string[]
  expect(lines.every((line) => /^╎.*╎$/.test(line))).toBe(true)
  expect(lines.join('').replace(/[^A-Z]/g, '')).toBe(props.label)
})

it.each(['message-box', 'empty-state'])(
  '%s refuses a disabled action by keyboard and mouse',
  (id) => {
    for (const disabled of [false, true]) {
      let count = 0
      const action = { id: 'retry', label: 'Retry', onPress: () => count++ }
      const app = createTestApp({
        columns: 48,
        rows: 12,
        mouse: true,
        view: (frame) =>
          withKit(frame, { skin: 'neutral', scheme: 'light' }, () => {
            if (id === 'message-box')
              messageBox(frame, frame.rect, { id, title: 'Failed', action, disabled })
            else emptyState(frame, frame.rect, { id, text: 'Failed', action, disabled })
          }),
      })
      const at = app.find('Retry')!
      expect(at).toBeTruthy()
      app.press('tab')
      expect(app.focused().startsWith('retry/')).toBe(!disabled)
      app.press('enter')
      app.click(at.x, at.y)
      expect(count).toBe(disabled ? 0 : 2)
    }
  },
)

it.each(['empty', 'message', 'row', 'two actions'])('%s keeps clicks inside its panel', (kind) => {
  let clicks = 0
  const two = kind === 'two actions'
  const label = two ? 'Reconnect now' : 'Reconnect to the shared workspace'
  const action = { id: 'retry', label, onPress: () => clicks++ }
  const actions = two ? [action, { id: 'remove', label: 'Remove add-on' }] : [action]
  const props = { id: 'panel', text: 'Offline', title: 'Offline', action, actions }
  const size = kind === 'empty' ? emptyStateSize : kind === 'message' ? messageBoxSize : listRowSize
  const draw = kind === 'empty' ? emptyState : kind === 'message' ? messageBox : listRowItem
  const rect = { x: 20, y: 0, ...size(props, 28) }
  const app = createTestApp({
    columns: 80,
    rows: rect.rows,
    mouse: true,
    view: (f) => withKit(f, { skin: 'neutral', scheme: 'light' }, () => draw(f, rect, props)),
  })
  const at = app.find('Reconnect')!
  expect(at).toBeTruthy()
  app.click(19, at.y)
  app.click(48, at.y)
  expect(clicks).toBe(0)
  app.click(at.x, at.y)
  expect(clicks).toBe(1)
  if (two) expect(app.find('Remove add-on')?.y).toBeGreaterThan(at.y)
})

it('distinguishes the current row without colour even with the focus ring', () => {
  for (const current of [true, false]) {
    const app = createTestApp({
      columns: 24,
      rows: 4,
      view: (f) =>
        withKit(f, { skin: 'neutral', scheme: 'light' }, () =>
          listRowItem(f, f.rect, { id: 'row', title: 'Files', current }),
        ),
    })
    expect(app.focused()).toBe('row/control')
    const at = app.find('Files')!
    expect(app.cell(at.x, at.y).underline).toBe(current)
  }
})
