/**
 * The bounded page walk behind `fetchPlaces()`. Same rules as
 * `web/lib/paginate.ts`. This module imports nothing, so `node --test` runs the
 * shipped loop; `places.ts` cannot be loaded there (`server-only`).
 *
 * The query API serves 100 rows by default and at most 1000, whatever `limit`
 * asks for, and a shortened page is not an error. The rules below keep the walk
 * from reading a shortened page as the end of the list:
 *
 *   - `limit` is clamped to `SERVER_MAX_PAGE_LIMIT`, and a caller that asked for
 *     more is warned once.
 *   - When a page carries `hasMore`, that decides whether to go on, not the page
 *     length. A page without it (a bare array) ends the walk when it is shorter
 *     than the clamped limit.
 *   - `nextOffset` moves the cursor when the server sends it, otherwise the RAW
 *     page length does. Never use a count taken after filtering: dropped rows
 *     would stall the cursor.
 *   - No progress stops the walk with `truncated: "no_advance"`. The server
 *     sends `hasMore` without `nextOffset` past offset 100 000, where another
 *     read would return the same page.
 *   - `maxPages` bounds the walk: `truncated: "cap"`.
 *   - A failed page (null) after the first returns the rows read so far with
 *     `truncated: "failed_page"`. It never throws.
 */

/**
 * The largest page the document query serves: `query_controller.ex` clamps
 * `limit` with `min(1000) |> max(1)`. Keep this in step with the controller and
 * with the constant of the same name in `web/lib/paginate.ts`.
 */
export const SERVER_MAX_PAGE_LIMIT = 1000;

/**
 * The rich page shape: the rows PLUS the query API's truncation signal. A
 * `fetchPage` callback may return this instead of a bare array to get exact
 * termination — `lib/places.ts` lifts the keys straight off the envelope
 * (`result.hasMore`, `result.nextOffset`).
 */
export interface FetchedPage {
  rows: unknown[];
  /** `result.hasMore` — EXACT: a row exists past this page. Omit when unknown. */
  hasMore?: boolean;
  /** `result.nextOffset` — the offset that reads the next page, when one exists. */
  nextOffset?: number;
}

/** What a `fetchPage` callback may hand back. `null` = this page failed. */
export type FetchedPageResult = unknown[] | FetchedPage | null;

export interface CollectedPages {
  rows: unknown[];
  /** undefined = clean termination: the corpus really is exhausted. */
  truncated?: "cap" | "failed_page" | "no_advance";
}

/** Has the over-limit warning already been emitted? Warn once per process, not
 * once per page — a 20-page walk must not print the same line 20 times. */
let warnedOverLimit = false;

/** Test seam: reset the once-only warning latch. Not used by shipped code. */
export function __resetPaginateWarnings(): void {
  warnedOverLimit = false;
}

function isFetchedPage(v: unknown[] | FetchedPage): v is FetchedPage {
  return !Array.isArray(v);
}

export async function collectAllPages(
  fetchPage: (limit: number, offset: number) => Promise<FetchedPageResult>,
  { limit, maxPages }: { limit: number; maxPages: number },
): Promise<CollectedPages> {
  // Never ask for more than the server will serve: a page cut to 1000 rows
  // would look like the short last page.
  const pageLimit = Math.max(1, Math.min(limit, SERVER_MAX_PAGE_LIMIT));
  if (limit > SERVER_MAX_PAGE_LIMIT && !warnedOverLimit) {
    warnedOverLimit = true;
    console.warn(
      `[paginate] requested page limit ${limit} exceeds the query API's ceiling ` +
        `of ${SERVER_MAX_PAGE_LIMIT}; walking in pages of ${SERVER_MAX_PAGE_LIMIT} instead. ` +
        `The server would have silently served ${SERVER_MAX_PAGE_LIMIT} rows per page.`,
    );
  }

  const rows: unknown[] = [];
  let offset = 0;
  for (let page = 0; page < maxPages; page++) {
    const result = await fetchPage(pageLimit, offset);
    if (result === null) {
      // First page failed: nothing was read, so there is nothing partial to flag.
      return page === 0 ? { rows } : { rows, truncated: "failed_page" };
    }

    const rich = isFetchedPage(result);
    const batch = rich ? result.rows : result;
    const hasMore = rich ? result.hasMore : undefined;
    rows.push(...batch);

    // EXACT termination when the server told us; the short-page inference only
    // as a fallback (sound now that `pageLimit` is never above the clamp).
    if (hasMore === false) return { rows };
    if (hasMore === undefined && batch.length < pageLimit) return { rows };

    // Forward progress. `nextOffset` when the server supplied an advancing one,
    // otherwise the RAW page length. Either way it must MOVE — a walk that
    // re-reads the same offset would spin to the cap re-collecting rows.
    const supplied = rich ? result.nextOffset : undefined;
    const advancing =
      typeof supplied === "number" && Number.isFinite(supplied) && supplied > offset;
    // The server says more rows exist but hands back no advancing cursor: it
    // does exactly that past the 100_000 offset ceiling, where a further read
    // re-serves THIS page. Advancing by page length there would re-collect the
    // same rows until the cap. Stop, and say why.
    if (hasMore === true && supplied === undefined) {
      return { rows, truncated: "no_advance" };
    }
    const next = advancing ? supplied : offset + batch.length;
    if (next <= offset) return { rows, truncated: "no_advance" };
    offset = next;
  }
  return { rows, truncated: "cap" };
}
