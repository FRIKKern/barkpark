import "server-only";
import { collectAllPages } from "./paginate";
import { normalizePlace, sortPlaces, type Place } from "./normalize";

// The `Place` shape is re-exported so every consumer keeps importing it from
// `@/lib/places` — the data layer stays the one public door, and `normalize.ts`
// is an implementation detail that exists so the pure half is TESTABLE.
export type { Place } from "./normalize";

/**
 * The data layer for Hundesteder.no — every page's source of places.
 *
 * Adapted from the monorepo's `web/lib/listings.ts`. Key differences:
 *
 *   - It reads one fixed type (published `place` documents in the
 *     `hundesteder` workspace) with a server-only bearer token that must never
 *     reach the browser: no NEXT_PUBLIC_ prefix, and every call is made from a
 *     Server Component.
 *   - `geo.{latitude,longitude}` arrive as STRINGS; `coord()` in normalize.ts
 *     parses them, and a place without a usable coordinate is dropped.
 *
 * This module NEVER throws. If the first page fails the list is empty; if a
 * later page fails it holds the places read so far. Either way a Server
 * Component still renders. Responses sit in Next's fetch cache with a short
 * revalidate window.
 */

/* ── env (server-only) ──────────────────────────────────────────────────── */

// Canonical Barkpark env names, with fallback to the old names so an
// already-deployed Vercel project keeps working. Canonical set: templates/DEPLOYING.md.
//   BARKPARK_API_URL  ← was BARKPARK_API_BASE   (base URL; here the scoped one)
//   BARKPARK_TOKEN    ← was BARKPARK_API_TOKEN  (server-only read token)
const API_BASE =
  process.env.BARKPARK_API_URL ??
  process.env.BARKPARK_API_BASE ??
  "https://api.barkpark.cloud/w/hundesteder/p/default";
const DATASET = process.env.BARKPARK_DATASET ?? "production";
const TOKEN =
  process.env.BARKPARK_TOKEN ?? process.env.BARKPARK_API_TOKEN ?? "";

const PLACE_TYPE = "place";
const REVALIDATE_SECONDS = 300;
// Pagination bounds: the query API defaults limit to
// 100 and CLAMPS it to 1000 (query_controller.ex), so an unpaginated query
// silently truncates at 100 published places. 1000/page x 20 pages = 20k
// places, far beyond any plausible corpus — the cap exists so a misbehaving
// upstream that always returns full pages cannot spin the walk forever, and
// hitting it is reported out loud, never absorbed.
const PLACES_PAGE_LIMIT = 1000;
const PLACES_MAX_PAGES = 20;

/* ── upstream fetch ─────────────────────────────────────────────────────── */

function authHeaders(): HeadersInit {
  const h: Record<string, string> = { Accept: "application/json" };
  if (TOKEN) h.Authorization = `Bearer ${TOKEN}`;
  return h;
}

async function bpFetch(path: string): Promise<unknown | null> {
  const url = `${API_BASE}${path}`;
  try {
    const res = await fetch(url, {
      headers: authHeaders(),
      next: { revalidate: REVALIDATE_SECONDS, tags: ["places"] },
    });
    if (!res.ok) return null;
    return (await res.json()) as unknown;
  } catch {
    return null;
  }
}

/**
 * Fetch every published place. Never throws — on any upstream failure or empty
 * result it returns `[]`, so callers render an empty state rather than crash.
 */
export async function fetchPlaces(): Promise<Place[]> {
  // One query without a limit returns at most 100 places and does not say that
  // more exist, so walk every page. The loop is in lib/paginate.ts.
  const { rows, truncated } = await collectAllPages(
    async (limit, offset) => {
      const json = await bpFetch(
        `/v1/data/query/${encodeURIComponent(
          DATASET,
        )}/${PLACE_TYPE}?filter[status]=published&limit=${limit}&offset=${offset}`,
      );
      if (json === null) return null;
      // Hand the walk the RICH page, not just the rows: `result.hasMore` is
      // the query API's EXACT truncation signal and `result.nextOffset` its
      // cursor, so the walk ends on what the server said, not on page length.
      const result =
        (json as {
          result?: { documents?: unknown[]; hasMore?: unknown; nextOffset?: unknown };
        }).result ?? {};
      return {
        rows: Array.isArray(result.documents) ? result.documents : [],
        ...(typeof result.hasMore === "boolean" ? { hasMore: result.hasMore } : {}),
        ...(typeof result.nextOffset === "number" && Number.isFinite(result.nextOffset)
          ? { nextOffset: result.nextOffset }
          : {}),
      };
    },
    { limit: PLACES_PAGE_LIMIT, maxPages: PLACES_MAX_PAGES },
  );
  if (truncated !== undefined) {
    // Render what was read, but log it: a directory that shrinks in silence
    // looks normal.
    console.warn(
      `[places] PAGINATION COULD NOT TERMINATE CLEANLY (${truncated}) — ` +
        `rendering the ${rows.length} places collected so far`,
    );
  }
  return rows
    .map(normalizePlace)
    .filter((p): p is Place => p !== null)
    .sort(sortPlaces);
}

/**
 * Fetch a single published place by slug. Searches the full list: the
 * dataset is small, and this reuses the cache entry of the listing pages.
 * Returns null when no place matches.
 */
export async function fetchPlaceBySlug(slug: string): Promise<Place | null> {
  const all = await fetchPlaces();
  return all.find((p) => p.slug === slug) ?? null;
}
