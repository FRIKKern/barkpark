import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DeadlineError, limit, shareDeadline } from '../check/limit.mjs'

beforeEach(() => vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] }))
afterEach(() => vi.useRealTimers())

describe('limit', () => {
  it('fails a promise that never settles with the name of what it was waiting for', async () => {
    const failure = expect(limit(() => new Promise(() => {}), 50, 'step "Space activates it"'))
      .rejects.toThrow('step "Space activates it" timed out after 0.05s')
    await vi.advanceTimersByTimeAsync(50)
    await failure
  })

  it('passes a settled value through', async () => {
    await expect(limit(() => Promise.resolve(7), 50, 'x')).resolves.toBe(7)
  })

  it('keeps the first deadline across both pages owned by a showroom context', async () => {
    const page = {}
    const reference = {}
    shareDeadline(page, reference)
    const pending = Promise.withResolvers()
    const read = limit(() => pending.promise, 50, 'showroom read', page).catch((error) => error)
    const layout = limit(() => pending.promise, 10, 'reference layout', reference).catch((error) => error)
    await vi.advanceTimersByTimeAsync(10)
    const first = await layout
    expect(first).toBeInstanceOf(DeadlineError)
    expect(first.message).toBe('reference layout timed out after 0.01s')
    expect(await read).toBe(first)
    const send = vi.fn()
    await expect(limit(send, 50, 'another showroom read', page)).rejects.toBe(first)
    expect(send).not.toHaveBeenCalled()
    pending.resolve()
    expect(vi.getTimerCount()).toBe(0)
  })
})
