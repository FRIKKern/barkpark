export class DeadlineError extends Error {}
export class PartCleanupError extends Error {}

export const STEP_MS = 5000
// Give cleanup the same time as a browser step, starting when the part runs out of time.
const PART_CLEANUP_MS = STEP_MS

const lifetimes = new WeakMap()
function lifetime(owner) {
  if (!lifetimes.has(owner)) lifetimes.set(owner, new AbortController())
  return lifetimes.get(owner)
}

/** The showroom and its reference page share the lifetime of their context. */
export function shareDeadline(owner, page) {
  lifetimes.set(page, lifetime(owner))
}

export const pageDeadline = (page) => lifetimes.get(page)?.signal.reason
export const checkPage = (page) => lifetimes.get(page)?.signal.throwIfAborted()

/** Start a call on a live page. The first deadline also rejects its other pending calls. */
export function limit(call, ms, what, page, detail = undefined) {
  return runWithDeadline(call, ms, what, page ? lifetime(page) : new AbortController(), detail)
}

async function runWithDeadline(call, ms, what, deadline, detail = undefined) {
  const { signal } = deadline
  signal.throwIfAborted()
  let abandon
  const late = new Promise((_, reject) => {
    abandon = () => reject(signal.reason)
    signal.addEventListener('abort', abandon, { once: true })
  })
  const timer = setTimeout(() => {
    const why = detail ? `: ${detail()}` : ''
    deadline.abort(new DeadlineError(`${what} timed out after ${ms / 1000}s${why}`))
  }, ms)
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

/** A part's own contexts, including creations the browser has yet to finish. */
export function partPages() {
  const deadline = new AbortController()
  const { signal } = deadline
  const contexts = new Map()
  let firstDeadline
  signal.addEventListener('abort', () => {
    firstDeadline ??= signal.reason
    for (const context of contexts.values()) if (context) lifetime(context).abort(signal.reason)
  }, { once: true })
  return {
    get error() { return firstDeadline },
    async open(create) {
      signal.throwIfAborted()
      const opening = create()
      contexts.set(opening, null)
      let context
      try {
        context = await opening
      } catch (error) {
        contexts.delete(opening)
        throw error
      }
      contexts.set(opening, context)
      context.once('close', () => contexts.delete(opening))
      const pageLifetime = lifetime(context)
      const pageSignal = pageLifetime.signal
      pageSignal.addEventListener('abort', () => { firstDeadline ??= pageSignal.reason }, { once: true })
      if (signal.aborted) pageLifetime.abort(signal.reason)
      signal.throwIfAborted()
      return context
    },
    async run(call, ms, what) {
      try {
        return await runWithDeadline(call, ms, what, deadline)
      } finally {
        if (signal.aborted) {
          // A rejected creation left no context to close. Pending creations close as soon as they resolve.
          const closeAll = () => Promise.all([...contexts.keys()].map((opening) => opening.then(closeContext, () => {})))
          try {
            await limit(closeAll, PART_CLEANUP_MS, 'closing browser contexts')
          } catch (cause) {
            throw new PartCleanupError(`${what} cleanup failed: ${cause?.message ?? cause}`, { cause })
          }
        }
      }
    },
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

// The part deadline and a reading's finally block must await the same close.
const closing = new WeakMap()
export async function closeContext(context) {
  if (!closing.has(context)) closing.set(context, context.close())
  await closing.get(context)
}

/** A close failure must preserve the deadline that ended the reading. */
export async function closePage(page, context = page.context()) {
  try {
    await closeContext(context)
  } catch (error) {
    if (!pageDeadline(page)) throw error
  }
}
