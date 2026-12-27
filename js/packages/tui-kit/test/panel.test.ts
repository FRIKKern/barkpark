import { createTestApp } from 'tui'
import { expect, it } from 'vitest'
import { emptyState, messageBox, statusBadge, statusBadgeSize, withKit } from '../src/index.ts'

it('a long badge keeps every letter and both ends inside its columns', () => {
  const props = { id: 'badge', label: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', tone: 'bad' as const }
  const size = statusBadgeSize(props, 12)
  expect(size).toEqual({ columns: 12, rows: 4 })
  const app = createTestApp({
    ...size,
    view: (frame) =>
      withKit(frame, { skin: 'neutral', scheme: 'light' }, () =>
        statusBadge(frame, frame.rect, props),
      ),
  })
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
