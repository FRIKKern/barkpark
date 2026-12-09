export class DeadlineError extends Error {}

/** Rejects with "<what> timed out after Ns" when `promise` has not settled in `ms`. */
export function limit(promise, ms, what) {
  let timer
  const late = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new DeadlineError(`${what} timed out after ${ms / 1000}s`)), ms)
  })
  return Promise.race([promise, late]).finally(() => clearTimeout(timer))
}

/** Restore temporary page changes while the page can still answer. The caller closes a timed-out page. */
export async function withPageCleanup(read, restore) {
  let timedOut = false
  try {
    return await read()
  } catch (error) {
    timedOut = error instanceof DeadlineError
    throw error
  } finally {
    if (!timedOut) await restore()
  }
}
