export class DeadlineError extends Error {}

const pages = new WeakMap()
function lifetime(page) {
  if (!pages.has(page)) pages.set(page, new AbortController())
  return pages.get(page)
}

/** The showroom and its reference page have one owner and are closed together. */
export function shareDeadline(page, ref) {
  pages.set(ref, lifetime(page))
}

export const pageDeadline = (page) => pages.get(page)?.signal.reason
export const checkPage = (page) => pages.get(page)?.signal.throwIfAborted()

/** Start a call on a live page. The first deadline also rejects its other pending calls. */
export async function limit(call, ms, what, page) {
  const deadline = page ? lifetime(page) : new AbortController()
  const { signal } = deadline
  signal.throwIfAborted()
  let abandon
  const late = new Promise((_, reject) => {
    abandon = () => reject(signal.reason)
    signal.addEventListener('abort', abandon, { once: true })
  })
  const timer = setTimeout(() => deadline.abort(new DeadlineError(`${what} timed out after ${ms / 1000}s`)), ms)
  try {
    const value = await Promise.race([call(), late])
    signal.throwIfAborted()
    return value
  } catch (error) {
    signal.throwIfAborted()
    throw error
  } finally {
    clearTimeout(timer)
    signal.removeEventListener('abort', abandon)
  }
}

/** Restore temporary changes only while the page can still answer. */
export async function withPageCleanup(page, read, restore) {
  try {
    checkPage(page)
    return await read()
  } finally {
    if (!pageDeadline(page)) await restore()
    checkPage(page)
  }
}

/** A close failure must preserve the deadline that ended the reading. */
export async function closePage(page, context = page.context()) {
  try {
    await context.close()
  } catch (error) {
    if (!pageDeadline(page)) throw error
  }
}
