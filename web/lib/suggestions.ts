/**
 * Reading `/api/find?suggest=1`: turns the route's answer into the
 * popular-query chips and keeps the reason an empty list is empty.
 *
 * The route sends `error: null` when the upstream answered (no popular queries
 * yet) and a reason string when it did not. This reader keeps that
 * distinction, so "nobody has searched yet" and "the endpoint is down" do not
 * look the same. The route answers 200 on the degraded path on purpose: a
 * missing chip row is logged for operators, never shown as a page error.
 *
 * It imports only a type, so it runs under bare `node --test`;
 * `components/finder.tsx` pulls in `next/navigation` and `phoenix`.
 */

import type { PopularQuery } from "./find.ts";

/** How many chips the idle status row has room for. */
export const POPULAR_CHIP_LIMIT = 6;

/**
 * Most words a popular query may have to earn a chip.
 *
 * Same value as the search-starter fork's `POPULAR_CHIP_MAX_WORDS`
 * (`templates/search-starter/lib/find.ts`), on purpose.
 */
export const POPULAR_CHIP_MAX_WORDS = 2;

/**
 * Longest a popular query may be (characters) to earn a chip.
 *
 * Same value as the fork's `POPULAR_CHIP_MAX_CHARS`. Two words can still be
 * long ("internationalisation checklist"), so the character bound is not
 * implied by the word bound and both are needed.
 */
export const POPULAR_CHIP_MAX_CHARS = 24;

/**
 * The finder's reading of one suggestions answer.
 *
 * `error` carries the SAME distinction the route draws: `null` means the
 * upstream answered and the corpus genuinely has no popular queries; a string
 * is the reason no answer was obtained. An empty `popular` with a null `error`
 * is a fact; an empty `popular` with a string is an absence of information.
 */
export interface SuggestionsReading {
  popular: PopularQuery[];
  error: string | null;
}

/** The shape the route answers with, as far as this reader depends on it. */
interface SuggestionsBody {
  popular?: unknown;
  error?: unknown;
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/** A usable chip: an object carrying a non-empty `query` string. */
function toPopular(v: unknown): PopularQuery | null {
  if (!isRecord(v)) return null;
  const query = typeof v.query === "string" ? v.query.trim() : "";
  if (query === "") return null;
  const count = typeof v.count === "number" && Number.isFinite(v.count) ? v.count : 0;
  return { query, count };
}

/**
 * Curate the raw popular-query pool down to the chips worth offering.
 *
 * `/api/find?suggest` returns the query log verbatim, which is mostly machine
 * traffic (whole-sentence agent probes, operator syntax), so the pool is
 * curated, not just capped.
 *
 * The rule is the search-starter fork's `curatePopularQueries`, thresholds and
 * all: at most {@link POPULAR_CHIP_MAX_WORDS} words AND at most
 * {@link POPULAR_CHIP_MAX_CHARS} characters, deduped case-insensitively (the
 * log records "Deploy" and "deploy" separately), capped at
 * {@link POPULAR_CHIP_LIMIT}. Input rank order is preserved — the pool arrives
 * sorted by popularity and the chip row's order IS that ranking.
 *
 * An empty result is not an error: {@link readSuggestions} still reports
 * `error: null`, because "everything was too long" is a fact about the corpus,
 * not a failure to reach upstream.
 */
export function curatePopularQueries(pool: PopularQuery[]): PopularQuery[] {
  const seen = new Set<string>();
  const chips: PopularQuery[] = [];
  for (const entry of pool) {
    const query = entry.query.trim();
    if (!query || query.length > POPULAR_CHIP_MAX_CHARS) continue;
    if (query.split(/\s+/).length > POPULAR_CHIP_MAX_WORDS) continue;
    const key = query.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    chips.push({ ...entry, query });
    if (chips.length >= POPULAR_CHIP_LIMIT) break;
  }
  return chips;
}

/**
 * Read the route's answer.
 *
 * A body that is not an object, or whose `popular` is not an array, yields no
 * chips and a reason, never a null error: "we learned nothing" and "the
 * upstream said there is nothing" must stay apart.
 */
export function readSuggestions(json: unknown): SuggestionsReading {
  if (!isRecord(json)) {
    return {
      popular: [],
      error: "suggestions response was not an object",
    };
  }

  const body = json as SuggestionsBody;
  // `answered` comes from `Array.isArray`, not the length: curation can empty
  // the list, and an emptied list still means "the upstream answered".
  const answered = Array.isArray(body.popular);
  const popular = answered
    ? curatePopularQueries(
        (body.popular as unknown[])
          .map(toPopular)
          .filter((p): p is PopularQuery => p !== null),
      )
    : [];

  // The route always sends `error` (null or a string). A body without it is an
  // OLDER route or something else answering this path — either way we did not
  // get the receipt, and saying `null` would assert an upstream answer we never
  // read. Absent `popular` too? Then there is nothing to report but the silence.
  if (typeof body.error === "string" && body.error.trim() !== "") {
    return { popular, error: body.error };
  }
  if (body.error === null) return { popular, error: null };
  if (!("error" in body)) {
    return {
      popular,
      error: answered
        ? null // a readable list without a receipt: the list itself is the answer
        : "suggestions response carried neither a list nor a reason",
    };
  }
  return { popular, error: "suggestions response carried an unreadable reason" };
}

/**
 * The reading for a suggestions fetch that never produced a body — a network
 * failure, an abort, an unparseable payload. Same shape as the answered path.
 */
export function suggestionsUnreachable(err: unknown): SuggestionsReading {
  const message = err instanceof Error ? err.message : String(err);
  return { popular: [], error: `suggestions unreachable: ${message}` };
}

/**
 * The operator-facing line for a failed suggestions read, or null when there is
 * nothing to say.
 *
 * Operator-facing only, not a user banner: the failure must leave a trace,
 * but a missing chip row is not a page failure.
 */
export function suggestionsNotice(reading: SuggestionsReading): string | null {
  if (reading.error === null) return null;
  return (
    `[finder] popular-query suggestions unavailable — ${reading.error}. ` +
    `The idle shortcut row is empty because nothing answered, NOT because the ` +
    `corpus has no popular queries; "did you mean" also loses this candidate pool.`
  );
}
