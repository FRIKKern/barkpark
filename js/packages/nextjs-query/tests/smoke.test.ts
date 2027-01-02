import { describe, it, expect } from 'vitest'

describe('@barkpark/nextjs-query', () => {
  it('reports the deferral and where to import useOptimisticDocument', async () => {
    const entry = import('../src/index')
    await expect(entry).rejects.toThrow(/Deferred to 1\.1/)
    await expect(entry).rejects.toThrow('@barkpark/nextjs/actions')
  })
})
